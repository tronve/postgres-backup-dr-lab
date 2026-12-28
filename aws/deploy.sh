#!/usr/bin/env bash
# terraform apply로 켜 둔 AWS에 주문 앱을 배포한다. 중간에 멈췄으면 다시 실행해도 된다.
# 사용법: aws/deploy.sh
set -euo pipefail
cd "$(dirname "$0")"
export AWS_PROFILE=deploy AWS_REGION=ap-northeast-2

ARGOCD_VERSION=v3.6.7   # k8s1과 같은 버전
ARGOCD_SHA256=d66136c93d0bb5af563e5dc784dfdf1276e13a2e2dbcd559454c84ebebcfbb04

k() { kubectl --context orders-aws "$@"; }
step() { printf '\n[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

step "1/7 kubectl을 AWS 클러스터에 연결"
CLUSTER=$(terraform output -raw cluster_name)
DB_HOST=$(terraform output -raw db_host)
DB_ADMIN=$(terraform output -raw db_admin)
URL=$(terraform output -raw url)
IMAGE=$(terraform -chdir=ecr output -raw repository_url)
aws eks update-kubeconfig --profile deploy --name "$CLUSTER" --alias orders-aws >/dev/null
k get nodes -L topology.kubernetes.io/zone

step "2/7 네임스페이스, RDS 인증서, DB로 나가는 길 막기"
curl -fsS -o "$tmp/ca.crt" "https://truststore.pki.rds.amazonaws.com/$AWS_REGION/$AWS_REGION-bundle.pem"
for ns in drimflow dbtools; do
  k create namespace "$ns" --dry-run=client -o yaml | k apply -f -
  # 권한을 낮춘 컨테이너만 뜰 수 있다 (root, 권한 상승 금지)
  k label namespace "$ns" pod-security.kubernetes.io/enforce=restricted --overwrite
  k -n "$ns" create configmap rds-ca --from-file="$tmp/ca.crt" --dry-run=client -o yaml | k apply -f -
done

k apply -f db-only-app.yaml

step "3/7 앱이 쓸 DB 계정"
sed "s|__DB_HOST__|$DB_HOST|" psql.yaml | k apply -f -
k -n dbtools wait --for=condition=Ready pod/psql --timeout=180s
# 앱 비밀번호는 처음 한 번만 만든다. 클러스터 안에만 있고 화면에도 Git에도 남지 않는다
if ! k -n drimflow get secret drimflow-db >/dev/null 2>&1; then
  openssl rand -hex 24 | tr -d '\n' | k -n drimflow create secret generic drimflow-db --from-file=password=/dev/stdin
fi
APP_PASSWORD=$(k -n drimflow get secret drimflow-db -o jsonpath='{.data.password}' | base64 --decode)
# 관리자 비밀번호는 AWS Secrets Manager에서 읽어 한 번 쓰고 버린다 (첫 줄이 비밀번호, 나머지가 SQL)
SECRET_ARN=$(terraform output -raw db_secret_arn)
ADMIN_PASSWORD=$(aws secretsmanager get-secret-value --secret-id "$SECRET_ARN" --query SecretString --output text \
  | python3 -c 'import json, sys; print(json.load(sys.stdin)["password"])')
{
  printf '%s\n' "$ADMIN_PASSWORD"
  echo "SELECT 'CREATE ROLE drimflow LOGIN' WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'drimflow') \\gexec"
  echo "ALTER ROLE drimflow PASSWORD '$APP_PASSWORD';"
  echo "GRANT CONNECT, CREATE ON DATABASE drimflow TO drimflow;"
} | k -n dbtools exec -i psql -- sh -c 'IFS= read -r PGPASSWORD; export PGPASSWORD; exec psql -X -q -v ON_ERROR_STOP=1 -U "$0" -f -' "$DB_ADMIN"
unset ADMIN_PASSWORD APP_PASSWORD
echo "drimflow 계정 준비됨"

step "4/7 ArgoCD $ARGOCD_VERSION (처음에는 몇 분 걸림)"
curl -fsS -o "$tmp/argocd.yaml" "https://raw.githubusercontent.com/argoproj/argo-cd/$ARGOCD_VERSION/manifests/install.yaml"
echo "$ARGOCD_SHA256  $tmp/argocd.yaml" | shasum -a 256 -c - >/dev/null
k create namespace argocd --dry-run=client -o yaml | k apply -f -
k apply -n argocd --server-side --force-conflicts -f "$tmp/argocd.yaml" >/dev/null
# 쓰지 않는 구성 요소는 끄고, GitHub는 30초마다 확인한다 (k8s1과 같게)
k -n argocd scale --replicas=0 deployment/argocd-dex-server deployment/argocd-notifications-controller deployment/argocd-applicationset-controller
k -n argocd patch configmap argocd-cm --type merge -p '{"data":{"timeout.reconciliation":"30s","timeout.reconciliation.jitter":"0"}}'
k -n argocd rollout restart deployment/argocd-repo-server statefulset/argocd-application-controller
for item in deployment/argocd-redis deployment/argocd-repo-server statefulset/argocd-application-controller deployment/argocd-server; do
  k -n argocd rollout status "$item" --timeout=600s
done

step "5/7 ArgoCD에 이 저장소를 배포하라고 등록"
sed -e "s|__IMAGE_REPOSITORY__|$IMAGE|" -e "s|__DB_HOST__|$DB_HOST|" ../k8s/argocd/application-aws.yaml | k apply -f -
for _ in $(seq 60); do k -n drimflow get deployment drimflow-demo >/dev/null 2>&1 && break; sleep 3; done
k -n drimflow rollout status deployment/drimflow-demo --timeout=300s

step "6/7 로드 밸런서로 앱에 닿는지"
# 다섯 번 연속으로 성공해야 넘어간다. 로드 밸런서가 앱이 있는 서버를 알아보기 전에는 앱이 없는 서버로도 보내
# 한 번 성공한 다음에도 끊길 수 있다.
ok=0
for _ in $(seq 60); do
  if curl -fsS -m 3 -o /dev/null "$URL/wf/api/system" 2>/dev/null; then ok=$((ok + 1)); else ok=0; fi
  [ "$ok" -ge 5 ] && break
  sleep 1
done
[ "$ok" -ge 5 ] || { echo "앱에 안정적으로 닿지 않습니다. 잠시 뒤 다시 실행하거나 로드 밸런서의 대상 상태를 확인하세요"; exit 1; }
curl -fsS -m 5 "$URL/wf/api/system"; echo

step "7/7 주문 흐름 넣기"
python3 load-flow.py "$URL/wf" order-demo.json

step "끝. 주소: $URL"
