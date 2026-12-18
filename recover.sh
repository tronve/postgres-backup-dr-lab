#!/usr/bin/env bash
# DB 서버(db1) VM이 사라진 뒤 실행한다.
# 견본 VM(db1-template)을 복제해 새 db1을 만들고, 구성과 데이터를 복구하고, 백업을 다시 연결한 뒤 앱을 붙인다.
# 구간별 걸린 시간을 화면과 drills/ 폴더의 기록 파일에 남긴다.
#
# 사용법: ./recover.sh
# 준비물: template.yml로 만든 견본 VM, group_vars/all/secret.yml의 ansible_become_password
set -euo pipefail
cd "$(dirname "$0")"

UTMCTL=${UTMCTL:-/Applications/UTM.app/Contents/MacOS/utmctl}
TEMPLATE=db1-template
VM=db1
DB_IP=$(awk '$1=="db1"{sub(/.*ansible_host=/,""); print $1}' inventory.ini)

# 훈련이면 drill-kill.sh가 적어 둔 사고 시각부터 잰다. 없으면 이 스크립트를 시작한 시각부터 잰다.
NOW=$(date +%s)
T0=$NOW
if [ -f .drill-t0 ]; then T0=$(cat .drill-t0); fi
LAST=$T0
mkdir -p drills
LOG="drills/$(date +%Y%m%d-%H%M%S).log"

say() { printf '\n== %s\n' "$1"; }
mark() {
  local now
  now=$(date +%s)
  printf '%s | %d초 | 누적 %d초\n' "$1" $((now - LAST)) $((now - T0)) | tee -a "$LOG"
  LAST=$now
}
fail() { echo "중단: $1" | tee -a "$LOG"; exit 1; }
on_error() {
  echo "실패한 채 끝남 (종료 코드 $1)" | tee -a "$LOG"
  echo "원인을 고친 뒤, 멈춘 단계의 명령부터 손으로 이어서 실행하거나 반쯤 만들어진 $VM VM을 지우고 다시 실행하세요. 기록: $LOG"
}
trap 'on_error $?' ERR

echo "시작 $(date '+%Y-%m-%d %H:%M:%S'), 기준 시각으로부터 $((NOW - T0))초 지남" | tee -a "$LOG"
echo "절차 버전 $(git rev-parse --short HEAD 2>/dev/null || echo 알 수 없음)" | tee -a "$LOG"

say "0. 사전 확인"
[ -n "$DB_IP" ] || fail "inventory.ini에서 db1 주소를 찾지 못했습니다"
grep -q '^ansible_become_password:' group_vars/all/secret.yml 2>/dev/null \
  || fail "group_vars/all/secret.yml에 ansible_become_password가 없습니다 (중간에 sudo 비밀번호를 묻지 않게 하기 위함)"
# 목록을 먼저 변수에 받는다. 파이프로 바로 grep -q 하면 pipefail 때문에 "있는데 없다"로 잘못 읽을 수 있다.
VMS=$("$UTMCTL" list)
if grep -q " $VM\$" <<< "$VMS"; then
  fail "UTM에 $VM VM이 아직 있습니다. 같은 주소의 서버를 두 대 켤 수 없으니, 실제로 사라진 경우에만 실행하세요"
fi
grep -q " $TEMPLATE\$" <<< "$VMS" || fail "견본 VM $TEMPLATE 이 없습니다 (template.yml 참고)"
mark "사고부터 복구 시작까지"

say "1. 백업 서버: WAL 수신 중지 (복구가 끝날 때까지 보관 폴더를 건드리지 않게)"
ansible backup -b -m ansible.builtin.command -a "systemctl stop pg-receivewal"
mark "WAL 수신 중지"

say "2. 견본을 복제해 새 $VM 만들기"
"$UTMCTL" clone "$TEMPLATE" --name "$VM"
started=no
for _ in $(seq 30); do
  if "$UTMCTL" start "$VM"; then started=yes; break; fi
  sleep 1
done
[ "$started" = yes ] || fail "$VM VM을 켜지 못했습니다"
# 복제본의 SSH 호스트 키는 견본의 것이다. 사라진 옛 서버의 키를 지우고 새로 받는다.
ssh-keygen -R "$DB_IP" >/dev/null 2>&1 || true
HOSTKEY=""
for _ in $(seq 120); do
  HOSTKEY=$(ssh-keyscan -T 2 -t ed25519 "$DB_IP" 2>/dev/null || true)
  case "$HOSTKEY" in *ssh-ed25519*) break ;; esac
  HOSTKEY=""
  sleep 1
done
[ -n "$HOSTKEY" ] || fail "새 서버가 $DB_IP 에서 응답하지 않습니다"
echo "$HOSTKEY" >> ~/.ssh/known_hosts
ansible db -m ansible.builtin.wait_for_connection -a "timeout=120"
mark "새 서버 준비"

say "3. DB 서버 구성 (site.yml)"
ansible-playbook site.yml --limit db
mark "서버 구성"

say "4. 데이터 복구 (restore.yml, 방식 B의 WAL)"
ansible-playbook restore.yml -e wal_source=stream
mark "데이터 복구"

say "5. WAL 수신 재개 확인 뒤 앱 재시작 (resume.yml)"
ansible-playbook resume.yml
mark "WAL 수신 재개와 앱 재시작"

# 훈련이면 drill-kill.sh가 넣어 둔 주문이 정확히 한 번 이어지는지까지 확인해야 "서비스 재개"로 친다.
if [ -f .drill-order ]; then
  say "6. 훈련 검증 (drill-verify.yml)"
  rm -f .drill-result
  ansible-playbook drill-verify.yml
  mark "훈련 검증"
  tee -a "$LOG" < .drill-result
fi
END1=$(date +%s)
echo "끝 1 (서비스 재개): 누적 $((END1 - T0))초" | tee -a "$LOG"

say "7. 새 베이스 백업 (rebackup.yml)"
ansible-playbook rebackup.yml
mark "새 베이스 백업"
END2=$(date +%s)
echo "끝 2 (정상화): 누적 $((END2 - T0))초" | tee -a "$LOG"

# 훈련이면, 사고 뒤 두 감시(백업 서버의 pg-monitor, 감시 서버의 Alertmanager)가 언제 알렸는지를 각 서버의 기록에서 읽어 덧붙인다.
# 사고 시각은 이 Mac의 시계, 알림 시각은 각 서버의 시계라 시계 차이(보통 1초 안쪽)만큼 오차가 있다.
if [ -f .drill-t0 ]; then
  EVENTS=$(ansible backup -m ansible.builtin.command -a "cat /var/lib/pg-monitor/events.log" 2>/dev/null || true)
  ALERT=$(awk -F'\t' -v t0="$T0" '$1 ~ /^[0-9]+$/ && $1 >= t0 && $3 ~ /DB 서버 응답 이상/ { print $1; exit }' <<< "$EVENTS")
  if [ -z "$ALERT" ]; then
    echo "감지(pg-monitor): 알림 기록 없음 (알림이 가기 전에 복구가 끝났거나 감시가 깔려 있지 않음)" | tee -a "$LOG"
  elif [ "$ALERT" -le "$NOW" ]; then
    echo "감지(pg-monitor): 사고 $((ALERT - T0))초 뒤 알림, 알림 $((NOW - ALERT))초 뒤 복구 시작" | tee -a "$LOG"
  else
    echo "감지(pg-monitor): 사고 $((ALERT - T0))초 뒤 알림 (복구를 알림보다 먼저 시작함)" | tee -a "$LOG"
  fi
  awk -F'\t' -v t0="$T0" '$1 ~ /^[0-9]+$/ && $1 >= t0 { printf "  사고 %d초 뒤 알림: %s\n", $1 - t0, $3 }' <<< "$EVENTS" | tee -a "$LOG"

  # 감시 서버(Prometheus + Alertmanager)가 Discord로 "DB 서버 응답 없음"을 실제로 보낸 시각. Alertmanager 기록의 "Notify success"에서 읽는다.
  # 시각은 감시 서버의 시계 기준이다.
  if grep -q '^\[monitor\]' inventory.ini; then
    AMLOG=$(ansible monitor -b -m ansible.builtin.command -a "journalctl -u prometheus-alertmanager --since @$T0 -o short-unix --no-pager" 2>/dev/null || true)
    AM_ALERT=$(awk '$1 ~ /^[0-9]+\.[0-9]+$/ && /Notify success/ && /DBDown\[[^]]*\]\[active\]/ { split($1, t, "."); print t[1]; exit }' <<< "$AMLOG")
    AM_OK=$(awk '$1 ~ /^[0-9]+\.[0-9]+$/ && /Notify success/ && /DBDown\[[^]]*\]\[resolved\]/ { split($1, t, "."); print t[1]; exit }' <<< "$AMLOG")
    if [ -z "$AM_ALERT" ]; then
      echo "감지(감시 서버): 알림 기록 없음 (알림이 가기 전에 복구가 끝났거나 감시 서버에 닿지 못함)" | tee -a "$LOG"
    elif [ "$AM_ALERT" -le "$NOW" ]; then
      echo "감지(감시 서버): 사고 $((AM_ALERT - T0))초 뒤 알림, 알림 $((NOW - AM_ALERT))초 뒤 복구 시작" | tee -a "$LOG"
    else
      echo "감지(감시 서버): 사고 $((AM_ALERT - T0))초 뒤 알림 (복구를 알림보다 먼저 시작함)" | tee -a "$LOG"
    fi
    [ -z "$AM_OK" ] || echo "  사고 $((AM_OK - T0))초 뒤 정상 복귀 알림 (감시 서버)" | tee -a "$LOG"
  fi
fi

rm -f .drill-t0 .drill-order .drill-result
echo
echo "기록: $LOG"
