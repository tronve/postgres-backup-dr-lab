#!/usr/bin/env bash
# Kubernetes에 올린 앱의 버전을 Git 커밋으로 올리거나 되돌리는 동안 주문이 이어지는지 보는 훈련.
#
#   ./k8s-rollout-drill.sh 1.4.1-SNAPSHOT   image.tag를 이 버전으로 바꿔 커밋하고 올림
#   ./k8s-rollout-drill.sh revert           마지막 배포 커밋을 되돌려(git revert) 이전 버전으로
#
# 주문은 app1의 drill-flow가 k8s1의 앱에 넣는다. 커밋을 올리면 ArgoCD가 알아서 배포하고, 이 스크립트는 지켜보기만 한다.
# 시작하기 전에 app1의 앱은 꺼져 있어야 한다 (DrimFlow는 같은 DB에 한 대만 실행할 수 있음).
# 끝나면 drills/<시각>-k8s-<이전>-<새 버전>.log 에 접수가 끊긴 시간, 멈춘 주문, 재고와 끝난 주문 수가 남는다.
set -euo pipefail
cd "$(dirname "$0")"

TARGET=${1:-}
WARM=${WARM:-15}         # 커밋 전에 주문을 흘리는 시간
AFTER=${AFTER:-10}       # 새 버전이 뜬 뒤 더 흘리는 시간
WATCH=${WATCH:-90}       # 부하를 멈춘 뒤 RUNNING으로 남은 실행이 사라지는지 지켜보는 시간
RATE=${RATE:-10}
WORKERS=${WORKERS:-8}
VALUES=k8s/chart/values.yaml
[ -n "$TARGET" ] || { sed -n '2,11p' "$0"; exit 1; }

ans() { ansible -i inventory.ini -i k8s/inventory.ini "$@"; }
on_app() { ans app -b -o -m shell -a "DRILL_FLOW_URL=$APP $1" 2>/dev/null | sed -n 's/.*(stdout) //p' | awk '{ gsub(/\\n/, "\n") } 1'; }   # Mac의 sed는 바꿀 말에 줄바꿈을 못 써서 awk를 쓴다
on_k8s() { ans k8s -b -o -m shell -a "$1" 2>/dev/null | sed -n 's/.*(stdout) //p'; }
tag() { sed -n 's/^  tag: \([^ ]*\).*/\1/p' "$VALUES"; }

APP="http://$(sed -n 's/^k8s1 .*ansible_host=\([0-9.]*\).*/\1/p' k8s/inventory.ini):$(sed -n 's/^nodePort: \([0-9]*\).*/\1/p' "$VALUES")/wf"
[ "$(git branch --show-current)" = main ] || { echo "main 브랜치에서 실행하세요 (ArgoCD가 main을 봅니다)"; exit 1; }
git diff --quiet HEAD || { echo "커밋하지 않은 수정이 있습니다. 먼저 커밋하거나 되돌리세요"; exit 1; }
git pull -q --ff-only

OLD=$(tag)
if [ "$TARGET" = revert ]; then
  LAST=$(git log -1 --format=%h --grep='^배포: ' -- "$VALUES")
  [ -n "$LAST" ] || { echo "되돌릴 배포 커밋이 없습니다"; exit 1; }
else
  [ "$TARGET" != "$OLD" ] || { echo "이미 $OLD 입니다"; exit 1; }
fi
[ "$(ans app -b -o -m shell -a 'systemctl is-active drimflow || true' 2>/dev/null | sed -n 's/.*(stdout) //p')" != active ] \
  || { echo "app1의 앱이 켜져 있습니다. 먼저 끄세요: ansible app -b -m systemd -a 'name=drimflow state=stopped'"; exit 1; }
RUNNING=$(on_app "curl -fsS -m 3 $APP/api/system" | sed -n 's/.*"drimflowVersion":"\([^"]*\)".*/\1/p' || true)
[ "$RUNNING" = "$OLD" ] || { echo "지금 떠 있는 버전(${RUNNING:-응답 없음})이 $VALUES 의 $OLD 와 다릅니다"; exit 1; }

ans all -b -m command -a "chronyc makestep" > /dev/null 2>&1 || true
echo "== 주문 넣기 시작 (${WARM}초 흘린 뒤 커밋)"
START=$(on_app "drill-flow start $RATE $WORKERS")
HOLD=$(on_app "drill-flow hold")
sleep "$WARM"
N0=$(on_app "drill-flow count")

if [ "$TARGET" = revert ]; then
  git revert --no-edit "$LAST" > /dev/null
  NEW=$(tag)
  git commit -q --amend -m "배포 되돌리기: $OLD → $NEW ($LAST 를 되돌림)"
else
  NEW=$TARGET
  # Mac의 sed와 리눅스의 sed는 -i의 쓰임이 달라 새 파일로 쓴 뒤 바꾼다
  sed "s/^  tag: .*/  tag: $NEW/" "$VALUES" > "$VALUES.new" && mv "$VALUES.new" "$VALUES"
  git commit -q -m "배포: $OLD → $NEW" -- "$VALUES"
fi
SHA=$(git rev-parse HEAD)
git push -q

mkdir -p drills
LOG="drills/$(date +%Y%m%d-%H%M%S)-k8s-$OLD-$NEW.log"
log() { echo "$*" | tee -a "$LOG"; }
log "Kubernetes 버전 교체 $OLD → $NEW, 커밋 ${SHA:0:7}, 올린 시각 $(date '+%Y-%m-%d %H:%M:%S')"
log "$START, 동시에 넣는 줄 $WORKERS"
log "$HOLD"
log "커밋 직전 주문 번호: $N0"

echo "== ArgoCD가 이 커밋을 배포하기를 기다리는 중 (최대 5분)"
# k8s1의 시계 하나로 잰다: 기다리기 시작 → ArgoCD가 커밋을 적용 → 새 버전이 준비됨
STEPS=$(on_k8s "k='k3s kubectl'; t0=\$(date +%s); synced=; for _ in \$(seq 300); do
  set -- \$(\$k -n argocd get application drimflow-demo -o jsonpath='{.status.sync.revision} {.status.sync.status} {.status.health.status}');
  [ -n \"\$synced\" ] || { [ \"\$1\" = $SHA ] && [ \"\$2\" = Synced ] && synced=\$((\$(date +%s) - t0)); };
  pods=\$(\$k -n drimflow get pods -o jsonpath='{range .items[*]}{.spec.containers[0].image} {.status.containerStatuses[0].ready} {end}');
  if [ -n \"\$synced\" ] && [ \"\$3\" = Healthy ] && [ \"\$pods\" = 'localhost/drimflow-demo:$NEW true ' ]; then echo \"\$synced \$((\$(date +%s) - t0))\"; exit 0; fi; sleep 1; done; echo 실패 \$1 \$2 \$3 \$pods")
case "$STEPS" in
  [0-9]*) log "커밋을 올린 뒤 ArgoCD가 적용하기까지 ${STEPS% *}초, 새 버전이 준비되기까지 ${STEPS#* }초" ;;
  *) log "5분 안에 배포되지 않음: ${STEPS:-k8s1에서 답이 없음}" ;;
esac
sleep "$AFTER"
on_app "drill-flow stop" > /dev/null

echo "== 결과"
on_app "drill-flow watch $WATCH" | tail -n 1 | tee -a "$LOG"
on_app "drill-flow report $N0" | tee -a "$LOG"
on_app "drill-flow approve" | tee -a "$LOG"
log "지금 버전: $(on_app "curl -fsS -m 3 $APP/api/system" | sed -n 's/.*"drimflowVersion":"\([^"]*\)".*/\1/p')"
echo
echo "기록: $LOG"
