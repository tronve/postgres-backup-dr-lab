#!/usr/bin/env bash
# AWS에서 주문을 계속 넣는 중에 하나를 멈추고, 주문 접수가 얼마나 끊기는지 잰다.
#
#   aws/drill.sh db   RDS를 대기 쪽으로 넘김 (다시 시작하면서 다른 가용 영역으로)
#
# 주문은 Mac에서 인터넷과 로드 밸런서를 거쳐 넣는다. VM 훈련과 같은 drill-flow를 쓰므로 결과를 나란히 비교할 수 있다.
# 끝나면 drills/<시각>-aws-<이름>.log 에 끊긴 시간, 잃은 주문, 재고 일치 여부가 남는다.
set -euo pipefail
cd "$(dirname "$0")"
export AWS_PROFILE=deploy AWS_REGION=ap-northeast-2

MODE=${1:-}
WARM=${WARM:-20}        # 사고 전에 주문을 흘리는 시간(초)
AFTER=${AFTER:-30}      # 다시 접수된 뒤 더 흘리는 시간(초)
LIMIT=${LIMIT:-900}     # 이만큼 기다려도 돌아오지 않으면 그대로 정리한다
RATE=${RATE:-5}         # 한 줄이 1초에 넣는 주문 수
WORKERS=${WORKERS:-4}   # 동시에 넣는 줄 수. 5 x 4로 VM 실험 8과 비슷한 초당 17건쯤이 된다
case "$MODE" in db) ;; *) sed -n '2,8p' "$0"; exit 1 ;; esac

k() { kubectl --context orders-aws "$@"; }
now() { python3 -c 'import time; print(f"{time.time():.3f}")'; }
since() { python3 -c 'import sys; print(f"{float(sys.argv[1]) - float(sys.argv[2]):.1f}")' "$(now)" "$1"; }
db() { aws rds describe-db-instances --db-instance-identifier orders --query "DBInstances[0].$1" --output text; }

URL=$(terraform output -raw url)
APP_DB_PASSWORD=$(k -n drimflow get secret drimflow-db -o jsonpath='{.data.password}' | base64 --decode)
export APP_DB_PASSWORD DRILL_FLOW_URL="$URL/wf" DRILL_FLOW_ENV=/dev/null
export DRILL_FLOW_STATE="${TMPDIR:-/tmp}/drill-flow-aws"
flow() { PATH="$PWD/bin:$PATH" python3 ../roles/drimflow_app/files/drill-flow "$@"; }

mkdir -p ../drills "$DRILL_FLOW_STATE"
rm -f "$DRILL_FLOW_STATE/log"
OUT="../drills/$(date +%Y%m%d-%H%M%S)-aws-$MODE.log"
log() { echo "$*" | tee -a "$OUT"; }

log "AWS 훈련 $MODE, 시작 $(date '+%Y-%m-%d %H:%M:%S'), 절차 버전 $(git rev-parse --short HEAD)"
log "앱: $(k -n drimflow get deployment drimflow-demo -o jsonpath='{.spec.template.metadata.labels.app\.kubernetes\.io/version}'), 서버 $(k -n drimflow get pod -l app.kubernetes.io/name=drimflow-demo -o jsonpath='{.items[0].spec.nodeName}')"

# 바로 앞 실험의 뒷정리가 끝나야 다시 넘길 수 있다
for _ in $(seq 60); do [ "$(db DBInstanceStatus)" = available ] && break; echo "DB가 준비되기를 기다림 ($(db DBInstanceStatus))"; sleep 10; done
[ "$(db DBInstanceStatus)" = available ] && [ "$(db MultiAZ)" = True ] || { echo "DB가 준비되지 않았습니다"; exit 1; }
curl -fsS -m 5 -o /dev/null "$URL/wf/api/system" || { echo "앱에 닿지 않습니다. 집 IP가 바뀌었으면 terraform.tfvars부터 다시 만드세요"; exit 1; }

echo; echo "== 주문 넣기 시작 (${WARM}초 뒤 사고)"
PATH="$PWD/bin:$PATH" python3 ../roles/drimflow_app/files/drill-flow _loop "$RATE" "$WORKERS" &
LOAD=$!
trap 'kill "$LOAD" 2>/dev/null || true' EXIT
for _ in $(seq 30); do [ -s "$DRILL_FLOW_STATE/log" ] && break; kill -0 "$LOAD" 2>/dev/null || break; sleep 1; done
[ -s "$DRILL_FLOW_STATE/log" ] || { echo "주문을 넣지 못했습니다"; exit 1; }
sleep "$WARM"

N0=$(flow count)
STARTED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
T0=$(now)
log "사고 직전 주문 번호: $N0"
aws rds reboot-db-instance --db-instance-identifier orders --force-failover --query 'DBInstance.DBInstanceStatus' --output text > /dev/null
log "사고: $(date '+%H:%M:%S') RDS를 대기 쪽으로 넘기라고 명령"

# RDS가 다 넘어갔다고 하고, 마지막 주문 20건이 모두 접수될 때까지 기다린다
events() { aws rds describe-events --source-type db-instance --source-identifier orders --start-time "$STARTED" --query 'Events[].[Date,Message]' --output text; }
steady() { [ "$(tail -n 20 "$DRILL_FLOW_STATE/log" | awk '$4 == 200 || $4 == 202' | wc -l | tr -d ' ')" = 20 ]; }
while :; do
  sleep 5
  moved=아직; seen=$(events || true); grep -qiE 'failover.*complete' <<< "$seen" && moved=끝
  orders=끊김; steady && orders=정상
  echo "  $(since "$T0")초: 넘기기 $moved, 주문 접수 $orders"
  [ "$moved" = 끝 ] && [ "$orders" = 정상 ] && break
  [ "$(since "$T0" | cut -d. -f1)" -lt "$LIMIT" ] || { log "${LIMIT}초 안에 돌아오지 않음"; break; }
done
echo "${AFTER}초 더 흘림"; sleep "$AFTER"
kill "$LOAD" 2>/dev/null || true
wait "$LOAD" 2>/dev/null || true
log "주문 멈춤: 사고 $(since "$T0")초 뒤"

echo; echo "== 결과"
python3 - "$DRILL_FLOW_STATE/log" "$T0" <<'PY' | tee -a "$OUT"
import collections
import sys

path, t0 = sys.argv[1], float(sys.argv[2])
rows = [line.split() for line in open(path, encoding="utf-8")]
rows = sorted((int(row[1]) / 1e9 - t0, int(row[2]) / 1e9 - t0, int(row[3])) for row in rows if len(row) == 5)
ok = lambda code: code in (200, 202)
failed = [row for row in rows if row[1] > 0 and not ok(row[2])]
if not failed:
    print("실패한 접수 없음")
else:
    before = max((answered for _, answered, code in rows if ok(code) and answered < failed[0][1]), default=0)
    after = min((answered for sent, answered, code in rows if ok(code) and sent > failed[-1][0]), default=None)
    print(f"첫 실패 직전 접수: 사고 {before:.1f}초 뒤")
    if after is None:
        print("그 뒤로 접수된 주문 없음")
    else:
        middle = sum(1 for _, answered, code in rows if ok(code) and before < answered < after)
        print(f"마지막 실패 뒤 첫 접수: 사고 {after:.1f}초 뒤")
        print(f"접수가 온전하지 않던 시간: {after - before:.1f}초 (그사이 실패 {len(failed)}건, 접수 {middle}건)")
    codes = collections.Counter("응답 없음" if code == 0 else f"HTTP {code}" for _, _, code in failed)
    print("실패한 응답: " + ", ".join(f"{name} {count}건" for name, count in codes.most_common()))
PY
flow report "$N0" 2>&1 | tee -a "$OUT" || true
log "AWS가 남긴 기록 (한국 시간):"
events | python3 -c '
import datetime, sys
for line in sys.stdin:
    when, _, message = line.rstrip("\n").partition("\t")
    if message:
        seen = datetime.datetime.fromisoformat(when.replace("Z", "+00:00"))
        print(f"  {seen.astimezone():%H:%M:%S} (사고 {seen.timestamp() - float(sys.argv[1]):+.0f}초) {message}")
' "$T0" | tee -a "$OUT"
flow watch 150 | tee -a "$OUT"
echo; echo "기록: drills/$(basename "$OUT")"
