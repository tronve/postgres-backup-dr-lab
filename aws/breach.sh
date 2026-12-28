#!/usr/bin/env bash
# 앱 하나가 뚫렸다고 보고, 그 자리에서 어디까지 갈 수 있는지 해 본다. 닿는지만 보고 아무것도 바꾸거나 지우지 않는다.
#
#   aws/breach.sh   결과는 drills/<시각>-aws-breach.log
#
# 앱 안에서: 뚫린 앱의 컨테이너에서 명령을 실행한다.
# 옆 파드에서: DB와 상관없는 파드(visitor)를 하나 띄워, 앱에서 훔친 비밀번호까지 가졌다고 본다. 끝나면 지운다.
set -euo pipefail
cd "$(dirname "$0")"
export AWS_PROFILE=deploy AWS_REGION=ap-northeast-2

k() { kubectl --context orders-aws "$@"; }
in_app() { k -n drimflow exec "$APP" -c app -- sh -c "$1" 2>/dev/null; }
in_visitor() { k -n visitor exec -i visitor -- sh -c "$1" 2>/dev/null; }

APP=$(k -n drimflow get pod -l app.kubernetes.io/name=drimflow-demo --field-selector status.phase=Running -o jsonpath='{.items[0].metadata.name}')
APP_NODE=$(k -n drimflow get pod "$APP" -o jsonpath='{.spec.nodeName}')
OTHER=''
for _ in $(seq 60); do
  OTHER=$(k get nodes --no-headers | awk -v app="$APP_NODE" '$1 != app && $2 == "Ready" {print $1; exit}')
  [ -n "$OTHER" ] && break
  echo "정상인 서버가 두 대가 되기를 기다림"; sleep 10
done
[ -n "$OTHER" ] || { echo "정상인 서버가 한 대뿐입니다"; exit 1; }
OTHER_IP=$(k get node "$OTHER" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
DB_HOST=$(terraform output -raw db_host)

mkdir -p ../drills
OUT="../drills/$(date +%Y%m%d-%H%M%S)-aws-breach.log"
log() { echo "$*" | tee -a "$OUT"; }
log "AWS 침입 시험, 시작 $(date '+%Y-%m-%d %H:%M:%S'), 절차 버전 $(git rev-parse --short HEAD)"

tmp=$(mktemp -d)
trap 'k delete namespace visitor --ignore-not-found --wait=false > /dev/null 2>&1 || true; rm -rf "$tmp"' EXIT
k create namespace visitor --dry-run=client -o yaml | k apply -f - > /dev/null
k label namespace visitor pod-security.kubernetes.io/enforce=restricted --overwrite > /dev/null
k -n dbtools get configmap rds-ca -o jsonpath='{.data.ca\.crt}' > "$tmp/ca.crt"
k -n visitor create configmap rds-ca --from-file="$tmp/ca.crt" --dry-run=client -o yaml | k apply -f - > /dev/null
sed -e "s|__DB_HOST__|$DB_HOST|" -e 's/^  name: psql$/  name: visitor/' -e 's/^  namespace: dbtools$/  namespace: visitor/' psql.yaml | k apply -f - > /dev/null
k -n visitor wait --for=condition=Ready pod/visitor --timeout=120s > /dev/null
sleep 10   # 새 파드에 네트워크 규칙이 걸릴 때까지
STARTED=$(python3 -c 'import time; print(int(time.time() * 1000))')

OPEN=0 TRIED=0
# try <무엇을> <결과: 열림이면 0>
try() {
  TRIED=$((TRIED + 1))
  if [ "$2" = 0 ]; then OPEN=$((OPEN + 1)); log "  열림  $1"; else log "  막힘  $1"; fi
}
# 연결이 맺어졌으면 time_connect가 0보다 크다. 권한이 없어 거절당해도 길은 열린 것이다
connects() { [ "$(in_app "curl -k -s -m 5 -o /dev/null -w '%{time_connect}' '$1' || true" | tr -d '0.')" != "" ] && echo 0 || echo 1; }
passes() { if "$@" > /dev/null 2>&1; then echo 0; else echo 1; fi; }

log "뚫린 앱 안에서:"
try "인터넷으로 나가기 (주문 자료를 밖으로 보내는 길)" "$(connects https://checkip.amazonaws.com)"
try "배포 도구 ArgoCD에 닿기" "$(connects https://argocd-server.argocd.svc.cluster.local)"
try "Kubernetes 관리 주소에 닿기" "$(connects https://kubernetes.default.svc.cluster.local)"
try "다른 서버의 관리 포트(kubelet)에 닿기" "$(connects "https://$OTHER_IP:10250")"
token() { [ "$(in_app "curl -s -m 5 -o /dev/null -w '%{http_code}' -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token || true")" = 200 ]; }
try "서버의 AWS 권한 가져가기" "$(passes token)"

log "상관없는 옆 파드에서:"
try "앱의 API를 로그인 없이 부르기" "$(passes in_visitor 'wget -q -T 5 -O /dev/null http://drimflow-demo.drimflow.svc.cluster.local:8080/wf/api/system')"
DB_REACHED=$(passes in_visitor 'pg_isready -q -t 5')
try "DB 포트에 닿기" "$DB_REACHED"
# shellcheck disable=SC2016  # $는 파드 안에서 풀린다
stolen() { in_app 'printf "%s\n" "$DB_PASSWORD"' | in_visitor 'IFS= read -r PGPASSWORD; export PGPASSWORD PGCONNECT_TIMEOUT=5; [ "$(psql -U drimflow -XAtc "select count(*) >= 0 from drimflow.execution")" = t ]'; }
try "훔친 비밀번호로 DB에 들어가 주문 읽기" "$(passes stolen)"
log "열린 길: ${TRIED}가지 중 ${OPEN}가지"

# ---------- 방금 한 일이 기록에 남았는지 ----------
EXECS=0 LOGINS=0
KEPT=$(aws logs describe-log-groups --log-group-name-prefix /aws/eks/orders/ --query 'length(logGroups)' --output text)
VISITOR_IP=$(k -n visitor get pod visitor -o jsonpath='{.status.podIP}')
APP_IP=$(k -n drimflow get pod "$APP" -o jsonpath='{.status.podIP}')
cloud() { aws logs filter-log-events --log-group-name "$1" --start-time "$STARTED" --filter-pattern "$2" --query 'events[].eventId' --output text 2>/dev/null | wc -w | tr -d ' '; }
if [ "$KEPT" != 0 ]; then
  echo "기록이 모일 때까지 최대 3분 기다림"
  for _ in $(seq 6); do
    EXECS=$(cloud /aws/eks/orders/cluster '{ $.objectRef.subresource = "exec" && $.objectRef.namespace = "drimflow" }' || true)
    LOGINS=$(cloud /aws/rds/instance/orders/postgresql "\"$VISITOR_IP\"" || true)
    [ "$EXECS" -gt 0 ] && { [ "$LOGINS" -gt 0 ] || [ "$DB_REACHED" != 0 ]; } && break
    sleep 30
  done
fi
DENIED=0
for node in $(k get nodes -o jsonpath='{.items[*].metadata.name}'); do
  k get --raw "/api/v1/nodes/$node/proxy/logs/aws-routed-eni/network-policy-agent.log" > "$tmp/agent" 2>/dev/null || { log "네트워크 규칙 기록을 못 읽은 서버: $node"; continue; }
  DENIED=$((DENIED + $(python3 drill-tools.py denied "$tmp/agent" "$STARTED" "$APP_IP" "$VISITOR_IP")))
done
[ "$KEPT" != 0 ] || log "클러스터와 DB의 기록을 모으는 곳이 아직 없음"
log "기록에 남은 것:"
log "  앱 안에서 명령을 실행한 기록 ${EXECS}건 (클러스터 감사 기록)"
log "  옆 파드가 DB에 접속한 기록 ${LOGINS}건 (DB 접속 기록, 길이 막혔으면 0이 맞음)"
log "  막힌 접속의 기록 ${DENIED}건 (서버의 네트워크 규칙 기록)"
echo; echo "기록: drills/$(basename "$OUT")"
