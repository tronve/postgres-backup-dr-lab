#!/usr/bin/env bash
# 요청이 계속 들어오는 중에 DB 서버를 잃는 훈련. 같은 부하로 두 가지 복구를 잰다.
#
#   ./drill-load-run.sh failover   db1 VM을 강제로 끄고(지우지는 않음) 대기 서버 db2를 승격, DB 주소를 db2로 옮김
#   ./drill-load-run.sh restore    drill-kill.sh(db1 VM 삭제) 바로 뒤에 recover.sh(백업에서 복구)
#
# 두 방식 모두 사고 직후 바로 복구를 시작한다. 알아채는 시간은 빼고 잰다 (실험 6에서 따로 쟀음).
# 부하는 앱 서버의 drill-load가 앱의 DB 계정으로 보내는 쓰기다. 사고 전 WARM초 동안 흘리고, 쓰기가 다시 되면 AFTER초 더 흘린다.
# 끝나면 drills/<시각>-<방식>.log 에 시간과 잃은 쓰기 수가 남는다.
# 그다음: failover 뒤에는 ./failback.sh, restore 뒤에는 ansible-playbook standby.yml 로 대기 서버를 다시 만든다.
set -euo pipefail
cd "$(dirname "$0")"

MODE=${1:-}
UTMCTL=${UTMCTL:-/Applications/UTM.app/Contents/MacOS/utmctl}
WARM=${WARM:-20}
AFTER=${AFTER:-15}
RATE=${RATE:-20}
case "$MODE" in failover|restore) ;; *) sed -n '2,11p' "$0"; exit 1 ;; esac

now() { python3 -c 'import time; print(f"{time.time():.3f}")'; }
since() { python3 -c "import sys; print(f'{float(sys.argv[1]) - float(sys.argv[2]):.1f}')" "$1" "$2"; }
# 한 서버 그룹에서 SQL 한 줄을 실행하고 결과만 돌려준다.
sql_on() {
  local args
  args=$(python3 -c 'import json, sys; print(json.dumps({"argv": ["runuser", "-u", "postgres", "--", "psql", "-XAtc", sys.argv[1]], "chdir": "/tmp"}))' "$2")
  ansible "$1" -b -o -m command -a "$args" 2>/dev/null | sed -n 's/.*(stdout) //p'
}
on_app() { ansible app -b -o -m command -a "$1" 2>/dev/null | sed -n 's/.*(stdout) //p'; }

mkdir -p drills
LOG="drills/$(date +%Y%m%d-%H%M%S)-$MODE.log"
log() { echo "$*" | tee -a "$LOG"; }
VERSION=$(git rev-parse --short HEAD 2>/dev/null || echo 알 수 없음)
git diff --quiet HEAD 2>/dev/null || VERSION="$VERSION (커밋 안 된 수정 있음)"

log "방식 $MODE, 시작 $(date '+%Y-%m-%d %H:%M:%S'), 절차 버전 $VERSION"

STANDBY=$(sql_on db "SELECT state || ' / ' || sync_state FROM pg_stat_replication WHERE application_name = 'db2'")
log "사고 전 대기 서버: ${STANDBY:-붙어 있지 않음}"
if [ "$MODE" = failover ]; then
  case "$STANDBY" in streaming*) ;; *) echo "대기 서버가 실시간으로 받고 있지 않습니다. ansible-playbook standby.yml 을 먼저 실행하세요"; exit 1 ;; esac
  "$UTMCTL" list | grep " started *db1\$" > /dev/null || { echo "db1 VM이 켜져 있지 않습니다"; exit 1; }
fi

# 확인은 부하를 켜기 전에 받는다. 입력을 기다리는 동안 Mac이 잠들면 VM이 멈춰 측정이 흐트러진다(실제로 봄).
if [ "$MODE" = failover ]; then
  printf 'db1 VM을 강제로 끄고 db2를 승격합니다 (db1은 지우지 않음). 계속하려면 db1 이라고 입력: '
else
  printf 'db1 VM을 강제 종료하고 삭제한 뒤 백업에서 복구합니다. 되돌릴 수 없습니다. 계속하려면 db1 이라고 입력: '
fi
read -r answer
[ "$answer" = db1 ] || { echo "취소했습니다"; exit 1; }

# 잠들었다 깬 VM은 시계가 늦을 수 있어 시작 전에 모두 맞춘다.
ansible all -b -m command -a "chronyc makestep" > /dev/null 2>&1 || true

echo
echo "== 부하 시작 (${WARM}초 흘린 뒤 사고)"
on_app "drill-load start $RATE" | tee -a "$LOG"
sleep "$WARM"

# 사고 직전의 쓰기 번호. 결과는 이 번호 뒤에서 찾으므로 Mac과 앱 서버의 시계 차이에 기대지 않는다.
N0=$(on_app "drill-load count")
log "사고 직전 쓰기 번호: $N0"

if [ "$MODE" = failover ]; then
  T0=$(now)
  "$UTMCTL" stop db1 --kill
  log "사고: $(date '+%H:%M:%S') db1 강제 종료"
  ansible standby -b -m command -a /usr/local/sbin/pg-takeover | tail -n 1
  log "승격 명령 끝: 사고 $(since "$(now)" "$T0")초 뒤"
else
  echo db1 | ./drill-kill.sh
  T0=$(cat .drill-t0)
  ./recover.sh
  log "복구 명령 끝: 사고 $(since "$(now)" "$T0")초 뒤 (구간별 시간은 recover.sh 기록)"
fi

log "사고 시각(epoch): $T0 / 결과 다시 내기: ansible app -b -m command -a \"drill-load report $T0 $N0\""

echo
echo "== 쓰기가 다시 되기를 기다림"
FIRST=""
DEADLINE=$(( $(date +%s) + 120 ))
while [ "$(date +%s)" -lt "$DEADLINE" ]; do
  FIRST=$(on_app "drill-load first-ack-after $T0 $N0")
  [ -n "$FIRST" ] && break
  sleep 1
done
if [ -n "$FIRST" ]; then
  echo "쓰기 재개 확인, ${AFTER}초 더 흘림"
  sleep "$AFTER"
fi
on_app "drill-load stop" > /dev/null

echo
echo "== 결과"
ansible app -b -m command -a "drill-load report $T0 $N0" 2>/dev/null | grep -v ' | ' | tee -a "$LOG"
echo
echo "기록: $LOG"
if [ "$MODE" = failover ]; then
  # 승격한 서버에서도 백업 서버가 WAL을 이어 받고 있는지 (서비스만 살고 백업이 끊기는 일이 실제로 있었다)
  RECV=$(sql_on standby "SELECT count(*) FROM pg_stat_replication WHERE application_name = 'pg_receivewal' AND state = 'streaming'")
  if [ "$RECV" = 1 ]; then log "승격 뒤 백업 서버의 WAL 수신: 이어짐"; else log "승격 뒤 백업 서버의 WAL 수신: 끊김 (확인 필요)"; fi
  echo "다음: ./failback.sh (db1을 다시 DB 서버로, db2를 대기 서버로 되돌림)"
else
  echo "다음: ansible-playbook standby.yml (대기 서버를 복구한 DB 서버에서 다시 받음)"
fi
