#!/usr/bin/env bash
# 훈련용: 사고를 낸다. 승인 대기 주문을 하나 넣어 둔 뒤(drill-order.yml),
# db1 VM을 강제 종료(전원 차단과 같음)하고 삭제한다.
# 사고 시각을 .drill-t0에 적어 두어 recover.sh가 그때부터 시간을 재게 한다.
# 되돌릴 수 없다. db1의 디스크가 사라지며, 남는 것은 백업 서버의 베이스 백업과 WAL뿐이다.
#
# 사용법: ./drill-kill.sh  (이어서 ./recover.sh)
# 알아채는 시간까지 재려면 Discord에 첫 알림(감시 서버나 pg-monitor 중 먼저 오는 것)이 온 것을 본 뒤에 ./recover.sh 를 실행한다.
set -euo pipefail
cd "$(dirname "$0")"

UTMCTL=${UTMCTL:-/Applications/UTM.app/Contents/MacOS/utmctl}
VM=db1

VMS=$("$UTMCTL" list)
grep -q " $VM\$" <<< "$VMS" || { echo "UTM에 $VM VM이 없습니다"; exit 1; }
grep -q " db1-template\$" <<< "$VMS" || { echo "견본 VM db1-template이 없습니다. 견본 없이 지우면 복구할 서버를 다시 설치해야 합니다"; exit 1; }
grep -q '^ansible_become_password:' group_vars/all/secret.yml 2>/dev/null \
  || { echo "group_vars/all/secret.yml에 ansible_become_password가 없습니다. 지운 뒤에 recover.sh가 멈추므로 먼저 넣으세요"; exit 1; }

printf '%s VM을 강제 종료하고 삭제합니다. 되돌릴 수 없습니다. 계속하려면 %s 이라고 입력: ' "$VM" "$VM"
read -r answer
[ "$answer" = "$VM" ] || { echo "취소했습니다"; exit 1; }

# 사고 직전 상태 만들기. 백업이 없거나, 주문이 백업 서버에 닿지 않으면 여기서 멈추고 VM은 지우지 않는다.
rm -f .drill-order .drill-result
ansible-playbook drill-order.yml
[ -f .drill-order ] || { echo ".drill-order가 만들어지지 않았습니다. VM은 지우지 않았습니다"; exit 1; }

date +%s > .drill-t0
echo "사고 시각 $(date '+%Y-%m-%d %H:%M:%S')"
"$UTMCTL" stop "$VM" --kill
for _ in $(seq 30); do
  STATE=$("$UTMCTL" status "$VM" || true)
  case "$STATE" in *stopped*) break ;; esac
  sleep 1
done
"$UTMCTL" delete "$VM"
VMS=$("$UTMCTL" list)
if grep -q " $VM\$" <<< "$VMS"; then echo "$VM 이 아직 남아 있습니다"; exit 1; fi
echo "$VM 삭제 완료. 이제 ./recover.sh 를 실행하세요 (알아채는 시간까지 재려면 Discord에 첫 알림이 온 것을 본 뒤에)"
