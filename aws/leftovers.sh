#!/usr/bin/env bash
# terraform destroy 뒤에 돈이 나가는 것이 남았는지 센다. 읽기만 하고 지우지 않는다. 모두 0이어야 한다.
# 이미지 저장소(aws/ecr)와 백업 사본(offsite)은 일부러 남겨 두는 것이라 세지 않는다.
set -euo pipefail
export AWS_PROFILE=deploy AWS_REGION=ap-northeast-2
count() {
  local name=$1 query=$2 found; shift 2
  found=$(aws "$@" --query "length($query)" --output json)
  printf '%4s  %s\n' "$found" "$name"
}
count "클러스터 (EKS)"          'clusters'                       eks list-clusters
count "서버 (EC2)"              'Reservations[].Instances[]'     ec2 describe-instances --filters Name=instance-state-name,Values=pending,running,stopping,stopped
count "DB (RDS)"                'DBInstances'                    rds describe-db-instances
count "DB 백업 (스냅숏)"        "DBSnapshots[?DBInstanceIdentifier=='orders']" rds describe-db-snapshots   # 다른 DB의 백업은 세지 않는다
count "로드 밸런서"             'LoadBalancers'                  elbv2 describe-load-balancers
count "NAT 게이트웨이"          'NatGateways'                    ec2 describe-nat-gateways --filter Name=state,Values=pending,available,deleting
count "공인 IP"                 'Addresses'                      ec2 describe-addresses
count "디스크 (EBS)"            'Volumes'                        ec2 describe-volumes
count "비밀번호 (Secrets)"      'SecretList'                     secretsmanager list-secrets
count "로그 (CloudWatch)"       "logGroups[?contains(logGroupName, 'orders')]" logs describe-log-groups --log-group-name-prefix /aws/
count "VPC (기본 VPC 빼고)"     'Vpcs'                           ec2 describe-vpcs --filters Name=is-default,Values=false
