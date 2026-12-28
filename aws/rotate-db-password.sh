#!/usr/bin/env bash
# 앱의 DB 비밀번호를 바꾸고, 옛 비밀번호가 더는 통하지 않는지 확인한다. 비밀번호가 샜다고 의심되면 실행한다.
# 앱을 다시 켜는 동안(1분쯤) 주문을 받지 못한다. 비밀번호는 화면에도 Git에도 남지 않는다.
set -euo pipefail
cd "$(dirname "$0")"
k() { kubectl --context orders-aws "$@"; }
# 첫 줄은 비밀번호, 나머지는 SQL로 넘긴다. 명령줄에 적으면 클러스터의 감사 기록에 남는다
sql() { { printf '%s\n' "$1"; cat; } | k -n dbtools exec -i psql -- sh -c 'IFS= read -r PGPASSWORD; export PGPASSWORD PGCONNECT_TIMEOUT=5; exec psql -XAtq -v ON_ERROR_STOP=1 -U drimflow -f -'; }

OLD=$(k -n drimflow get secret drimflow-db -o jsonpath='{.data.password}' | base64 --decode)
NEW=$(openssl rand -hex 24)
APP_IP=$(k -n drimflow get pod -l app.kubernetes.io/name=drimflow-demo --field-selector status.phase=Running -o jsonpath='{.items[0].status.podIP}')

sql "$OLD" <<< "ALTER ROLE drimflow PASSWORD '$NEW';"
printf %s "$NEW" | k -n drimflow create secret generic drimflow-db --from-file=password=/dev/stdin --dry-run=client -o yaml | k apply -f - > /dev/null 2>&1
echo "비밀번호를 바꿈"
# 옛 비밀번호로 이미 들어와 있는 접속도 끊는다. 앱의 연결은 앱을 다시 켤 때 닫힌다
CUT=$(sql "$NEW" <<< "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity WHERE usename = 'drimflow' AND pid <> pg_backend_pid() AND host(client_addr) <> '$APP_IP';")
echo "앱이 아닌 접속 끊음: ${CUT}개"
k -n drimflow rollout restart deployment/drimflow-demo > /dev/null
k -n drimflow rollout status deployment/drimflow-demo --timeout=300s
if sql "$OLD" <<< 'SELECT 1;' > /dev/null 2>&1; then echo "옛 비밀번호가 아직 통합니다"; exit 1; fi
[ "$(sql "$NEW" <<< 'SELECT 1;')" = 1 ] && echo "옛 비밀번호: 거절됨 / 새 비밀번호: 통함"
