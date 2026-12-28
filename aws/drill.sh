#!/usr/bin/env bash
# AWS에서 주문을 계속 넣는 중에 하나를 멈추고, 주문 접수가 얼마나 끊기는지 잰다.
#
#   aws/drill.sh db     RDS를 대기 쪽으로 넘김 (다시 시작하면서 다른 가용 영역으로)
#   aws/drill.sh node   앱이 도는 서버의 전원을 끔 (정상 종료 절차 없이)
#   aws/drill.sh az     앱과 DB가 있는 가용 영역을 통째로 끊음 (네트워크 차단, 서버 전원 끄기, DB 넘기기)
#
# 주문은 Mac에서 인터넷과 로드 밸런서를 거쳐 넣는다. VM 훈련과 같은 drill-flow를 쓰므로 결과를 나란히 비교할 수 있다.
# 끝나면 drills/<시각>-aws-<이름>.log 에 끊긴 시간, 잃은 주문, 재고 일치 여부가 남는다.
# 원인을 찾을 때 볼 앱 로그와 클러스터 기록은 drills/debug/ 에 따로 모은다. Git에는 올리지 않는다.
# 끈 서버는 AWS가 지우고 새 서버로 바꾼다. 다음 실험은 서버 2대와 DB가 모두 정상이 될 때까지 기다렸다가 시작한다.
set -euo pipefail
cd "$(dirname "$0")"
export AWS_PROFILE=deploy AWS_REGION=ap-northeast-2

MODE=${1:-}
WARM=${WARM:-20}        # 사고 전에 주문을 흘리는 시간(초)
AFTER=${AFTER:-30}      # 다시 접수된 뒤 더 흘리는 시간(초)
LIMIT=${LIMIT:-900}     # 이만큼 기다려도 돌아오지 않으면 그대로 정리한다
RATE=${RATE:-5}         # 한 줄이 1초에 넣는 주문 수
WORKERS=${WORKERS:-4}   # 동시에 넣는 줄 수. 5 x 4로 VM 실험 8과 비슷한 초당 17건쯤이 된다
case "$MODE" in db|node|az) ;; *) sed -n '2,12p' "$0"; exit 1 ;; esac

k() { kubectl --context orders-aws "$@"; }
now() { python3 -c 'import time; print(f"{time.time():.3f}")'; }
since() { python3 -c 'import sys; print(f"{float(sys.argv[1]) - float(sys.argv[2]):.1f}")' "$(now)" "$1"; }
db() { aws rds describe-db-instances --db-instance-identifier orders --query "DBInstances[0].$1" --output text; }
app_pod() { k -n drimflow get pod -l app.kubernetes.io/name=drimflow-demo -o jsonpath="{.items[0].$1}"; }
zone_of() { k get node "$1" -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}'; }
ready_nodes() { k get nodes --no-headers | awk '$2 == "Ready"' | wc -l | tr -d ' '; }

URL=$(terraform output -raw url)
DB_HOST=$(terraform output -raw db_host)
APP_DB_PASSWORD=$(k -n drimflow get secret drimflow-db -o jsonpath='{.data.password}' | base64 --decode)
export APP_DB_PASSWORD DRILL_FLOW_URL="$URL/wf" DRILL_FLOW_ENV=/dev/null
export DRILL_FLOW_STATE="${TMPDIR:-/tmp}/drill-flow-aws"
flow() { PATH="$PWD/bin:$PATH" python3 ../roles/drimflow_app/files/drill-flow "$@"; }

# 지금 일하는 DB가 있는 영역. RDS가 알려 주는 값은 DB를 넘긴 뒤 한동안 옛 영역이라,
# DB에 직접 접속해 받은 IP가 어느 서브넷인지로 본다 (main.tf의 db_a, db_b)
db_zone() {
  case "$("$PWD/bin/psql" -XAtc 'select host(inet_server_addr())')" in
    10.0.2.*) echo ap-northeast-2a ;;
    10.0.3.*) echo ap-northeast-2c ;;
    *) echo "DB가 있는 영역을 알아내지 못했습니다" >&2; return 1 ;;
  esac
}

# 꺼진 앱(주소 $APP_IP)이 DB에 남긴 연결과, DrimFlow의 실행 잠금(한 번에 한 앱만 실행)을 누가 쥐고 있는지
left_behind() {
  "$PWD/bin/psql" -XAtq -c "
    select format('꺼진 앱이 남긴 연결 %s개(끝나지 않은 트랜잭션 %s개), 실행 잠금: %s',
      count(*) filter (where dead), count(*) filter (where dead and state <> 'idle'),
      coalesce(max(case when dead then '꺼진 앱' else '새 앱' end) filter (where locked), '없음'))
    from (select host(client_addr) = '$APP_IP' as dead, state,
            exists (select 1 from pg_locks l where l.pid = a.pid and l.locktype = 'advisory') as locked
          from pg_stat_activity a where usename = 'drimflow' and pid <> pg_backend_pid()) seen"
}
debug() {
  local pod
  pod=$(k -n drimflow get pod -l app.kubernetes.io/name=drimflow-demo --sort-by=.metadata.creationTimestamp -o name | tail -n 1)
  echo "== 파드"; k -n drimflow get pods -o wide
  echo "== 클러스터 기록"; k -n drimflow get events --sort-by=.lastTimestamp
  echo "== 주소 안내(CoreDNS)"; k -n kube-system get pods -l k8s-app=kube-dns -o wide; k -n kube-system get events --sort-by=.lastTimestamp | grep -i coredns
  echo "== DB의 끊긴 연결 확인 설정"; "$PWD/bin/psql" -XAt -c "select name, setting, reset_val from pg_settings where name like 'tcp_%'"
  echo "== 다시 켜지기 전 앱 로그"; k -n drimflow logs "$pod" --previous
  echo "== 앱 로그"; k -n drimflow logs "$pod"
}

tmp=$(mktemp -d)
LOAD='' FENCE='' OPEN_ACL=''
# 막아 둔 네트워크는 어떻게 끝나든 되돌린다
finish() {
  [ -z "$LOAD" ] || kill "$LOAD" 2>/dev/null || true
  if [ -n "$FENCE" ]; then
    echo "네트워크를 원래대로 되돌림"
    local id
    for id in $(aws ec2 describe-network-acls --network-acl-ids "$FENCE" --query 'NetworkAcls[0].Associations[].NetworkAclAssociationId' --output text); do
      aws ec2 replace-network-acl-association --association-id "$id" --network-acl-id "$OPEN_ACL" > /dev/null
    done
    aws ec2 delete-network-acl --network-acl-id "$FENCE"
    FENCE=''
  fi
  rm -rf "$tmp"
}
trap finish EXIT

# ---------- 준비: 앞 실험의 뒷정리가 끝나고 모두 정상인지 ----------
# 앞 실험에서 끈 서버는 한동안 명단에 남고, 거기 있던 앱도 "정리 중"으로 남는다. 새 앱과 헷갈리지 않게 명단에서 지운다
forget_stopped() {
  local node instance
  for node in $(k get nodes --no-headers | awk '$2 ~ /^NotReady/ {print $1}'); do
    instance=$(k get node "$node" -o jsonpath='{.spec.providerID}')
    case "$(aws ec2 describe-instances --instance-ids "${instance##*/}" --query 'Reservations[0].Instances[0].State.Name' --output text)" in
      stopping|stopped|shutting-down|terminated) echo "앞 실험에서 끈 서버를 명단에서 지움"; k delete node "$node" > /dev/null ;;
    esac
  done
}
for _ in $(seq 90); do
  forget_stopped
  STATUS=$(db DBInstanceStatus) NODES=$(ready_nodes)
  APPS=$(k -n drimflow get pods -l app.kubernetes.io/name=drimflow-demo --no-headers | wc -l | tr -d ' ')
  READY=no; [ "$STATUS" = available ] && [ "$NODES" -ge 2 ] && [ "$APPS" = 1 ] && READY=yes && break
  echo "준비를 기다림 (DB $STATUS, 정상인 서버 ${NODES}대, 앱 ${APPS}개)"; sleep 10
done
[ "$READY" = yes ] && [ "$(db MultiAZ)" = True ] || { echo "DB나 서버가 준비되지 않았습니다"; exit 1; }
k -n kube-system rollout status deployment/coredns --timeout=180s > /dev/null
k -n drimflow rollout status deployment/drimflow-demo --timeout=180s > /dev/null

NODE=$(app_pod spec.nodeName)
if [ "$MODE" = az ]; then
  # 가장 나쁜 경우를 보려고 앱을 일하는 DB와 같은 영역에 둔다
  ZONE=$(db_zone)
  if [ "$(zone_of "$NODE")" != "$ZONE" ]; then
    echo "앱을 DB가 있는 ${ZONE}로 옮김"
    k cordon "$NODE" > /dev/null
    k -n drimflow delete pod "$(app_pod metadata.name)" > /dev/null
    k -n drimflow rollout status deployment/drimflow-demo --timeout=180s > /dev/null
    k uncordon "$NODE" > /dev/null
    NODE=$(app_pod spec.nodeName)
  fi
  [ "$(zone_of "$NODE")" = "$ZONE" ] || { echo "앱을 ${ZONE}로 옮기지 못했습니다"; exit 1; }
fi
if [ "$MODE" != db ]; then
  APP_IP=$(app_pod status.podIP)
  INSTANCE=$(k get node "$NODE" -o jsonpath='{.spec.providerID}'); INSTANCE=${INSTANCE##*/}
  # 결과를 셀 psql 파드가 함께 꺼지지 않게 다른 서버에 둔다
  OTHER=$(k get nodes --no-headers | awk -v broken="$NODE" '$1 != broken && $2 == "Ready" {print $1; exit}')
  if [ "$(k -n dbtools get pod psql -o jsonpath='{.spec.nodeName}' 2>/dev/null)" != "$OTHER" ]; then
    k -n dbtools delete pod psql --ignore-not-found --force --grace-period=0 > /dev/null 2>&1
    sed "s|__DB_HOST__|$DB_HOST|" psql.yaml | k patch --local -f - --type merge -p "{\"spec\":{\"nodeName\":\"$OTHER\"}}" -o yaml | k apply -f - > /dev/null
    k -n dbtools wait --for=condition=Ready pod/psql --timeout=120s > /dev/null
  fi
fi
if [ "$MODE" = az ]; then
  VPC=$(aws ec2 describe-subnets --filters Name=tag:project,Values=aws_project --query 'Subnets[0].VpcId' --output text)
  SUBNETS=$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC" "Name=availability-zone,Values=$ZONE" --query 'Subnets[].SubnetId' --output text)
  OPEN_ACL=$(aws ec2 describe-network-acls --filters "Name=vpc-id,Values=$VPC" Name=default,Values=true --query 'NetworkAcls[0].NetworkAclId' --output text)
fi
for _ in $(seq 20); do curl -fsS -m 3 -o /dev/null "$URL/wf/api/system" 2>/dev/null && REACHED=yes && break; sleep 3; done
[ "${REACHED:-}" = yes ] || { echo "앱에 닿지 않습니다. 집 IP가 바뀌었으면 terraform.tfvars부터 다시 만드세요"; exit 1; }

mkdir -p ../drills "$DRILL_FLOW_STATE"
rm -f "$DRILL_FLOW_STATE/log"
OUT="../drills/$(date +%Y%m%d-%H%M%S)-aws-$MODE.log"
log() { echo "$*" | tee -a "$OUT"; }
log "AWS 훈련 $MODE, 시작 $(date '+%Y-%m-%d %H:%M:%S'), 절차 버전 $(git rev-parse --short HEAD)"
log "앱 $(k -n drimflow get deployment drimflow-demo -o jsonpath='{.spec.template.metadata.labels.app\.kubernetes\.io/version}'), 앱이 있는 영역 $(zone_of "$NODE"), 일하는 DB의 영역 $(db_zone)"
log "서버가 응답하지 않을 때 앱을 옮기기까지: $(app_pod 'spec.tolerations[?(@.key=="node.kubernetes.io/unreachable")].tolerationSeconds')초"

log "주소 안내(CoreDNS)가 있는 영역: $(for n in $(k -n kube-system get pods -l k8s-app=kube-dns -o jsonpath='{.items[*].spec.nodeName}'); do zone_of "$n"; echo; done | xargs)"

echo; echo "== 주문 넣기 시작 (${WARM}초 뒤 사고)"
PATH="$PWD/bin:$PATH" python3 ../roles/drimflow_app/files/drill-flow _loop "$RATE" "$WORKERS" &
LOAD=$!
for _ in $(seq 30); do [ -s "$DRILL_FLOW_STATE/log" ] && break; kill -0 "$LOAD" 2>/dev/null || break; sleep 1; done
[ -s "$DRILL_FLOW_STATE/log" ] || { echo "주문을 넣지 못했습니다"; exit 1; }
sleep "$WARM"

# ---------- 사고 ----------
N0=$(flow count)
STARTED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
T0=$(now)
log "사고 직전 주문 번호: $N0"
if [ "$MODE" = az ]; then
  # 규칙이 하나도 없는 출입 명단은 모두 막는다. 영역의 서브넷 셋(공개, 앱, DB)을 여기에 붙인다
  FENCE=$(aws ec2 create-network-acl --vpc-id "$VPC" --query NetworkAcl.NetworkAclId --output text)
  for subnet in $SUBNETS; do
    id=$(aws ec2 describe-network-acls --filters "Name=association.subnet-id,Values=$subnet" --query "NetworkAcls[0].Associations[?SubnetId=='$subnet'].NetworkAclAssociationId | [0]" --output text)
    aws ec2 replace-network-acl-association --association-id "$id" --network-acl-id "$FENCE" > /dev/null
  done
  log "사고 +$(since "$T0")초: $ZONE 네트워크 차단"
fi
if [ "$MODE" != db ]; then
  aws ec2 stop-instances --instance-ids "$INSTANCE" --skip-os-shutdown --force > /dev/null
  log "사고 +$(since "$T0")초: $(zone_of "$NODE") 앱 서버 전원 끄기 명령"
fi
if [ "$MODE" != node ]; then
  aws rds reboot-db-instance --db-instance-identifier orders --force-failover > /dev/null
  log "사고 +$(since "$T0")초: DB를 대기 쪽으로 넘기라고 명령"
fi

# ---------- 돌아올 때까지: DB가 넘어갔고, 앱이 다른 서버에서 준비됐고, 마지막 주문 20건이 모두 접수됨 ----------
events() { aws rds describe-events --source-type db-instance --source-identifier orders --start-time "$STARTED" --query 'Events[].[Date,Message]' --output text; }
steady() { [ "$(tail -n 20 "$DRILL_FLOW_STATE/log" | awk '$4 == 200 || $4 == 202' | wc -l | tr -d ' ')" = 20 ]; }
LAST='' LEFT='' MOVED=$([ "$MODE" = db ] && echo yes || echo no) SWITCHED=$([ "$MODE" = node ] && echo yes || echo no)
while :; do
  sleep 3
  if [ "$SWITCHED" = no ]; then
    seen=$(events || true)
    if grep -qiE 'failover.*complete' <<< "$seen"; then SWITCHED=yes; log "사고 +$(since "$T0")초: DB가 넘어감"; fi
  fi
  if [ "$MODE" != db ] && k get nodes -o json > "$tmp/nodes" 2>/dev/null && k -n drimflow get pods -o json > "$tmp/pods" 2>/dev/null; then
    line=$(python3 drill-tools.py state "$tmp/nodes" "$tmp/pods" "$NODE")
    [ "${line#?}" = "$LAST" ] || { LAST=${line#?}; log "사고 +$(since "$T0")초: $LAST"; }
    if [ "${line%"${line#?}"}" = + ]; then MOVED=yes; else MOVED=no; fi
  fi
  if [ "$MODE" = node ] && line=$(left_behind 2>/dev/null) && [ "$line" != "$LEFT" ]; then LEFT=$line; log "사고 +$(since "$T0")초: $LEFT"; fi
  orders=끊김; if steady; then orders=정상; fi
  passed=$(since "$T0")
  echo "  ${passed}초: 주문 접수 $orders"
  [ "$SWITCHED" = yes ] && [ "$MOVED" = yes ] && [ "$orders" = 정상 ] && break
  [ "${passed%.*}" -lt "$LIMIT" ] || { log "${LIMIT}초 안에 돌아오지 않음"; break; }
done
echo "${AFTER}초 더 흘림"; sleep "$AFTER"
kill "$LOAD" 2>/dev/null || true
wait "$LOAD" 2>/dev/null || true
LOAD=''
log "주문 멈춤: 사고 $(since "$T0")초 뒤"

echo; echo "== 결과"
python3 drill-tools.py orders "$DRILL_FLOW_STATE/log" "$T0" | tee -a "$OUT"
flow report "$N0" 2>&1 | tee -a "$OUT" || true
if [ "$MODE" != node ]; then
  log "RDS가 남긴 기록:"
  events | python3 drill-tools.py events "$T0" | tee -a "$OUT"
fi
flow watch 150 | tee -a "$OUT"
# 계정 번호(12자리)는 가린다
mkdir -p ../drills/debug
DEBUG="../drills/debug/$(basename "$OUT" .log).txt"
debug 2>&1 | sed -E 's/[0-9]{12}/XXXX/g' > "$DEBUG" || true
echo; echo "기록: drills/$(basename "$OUT")"
echo "원인을 찾을 때 볼 로그: drills/debug/$(basename "$DEBUG") (Git에 올리지 않음)"
