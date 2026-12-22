#!/usr/bin/env bash
# 승격 훈련(drill-load-run.sh failover) 뒤 원래 구성으로 되돌린다.
#   db2가 넘겨받은 DB 주소를 내려놓고 멈춤 → db1 VM을 다시 켬 → 다른 서버들이 주소를 다시 찾게 함
#   → 승격한 동안의 백업과 WAL을 옆으로 치우고 수신 재개 → db2를 db1에서 새로 받아 대기 서버로 (standby.yml)
#   → 새 베이스 백업
# 실습용 되돌리기다. db2가 승격된 뒤에 받은 쓰기는 버리고, db1이 꺼질 때의 데이터로 돌아간다.
set -euo pipefail
cd "$(dirname "$0")"
UTMCTL=${UTMCTL:-/Applications/UTM.app/Contents/MacOS/utmctl}
DB_IP=$(awk '$1=="db1"{sub(/.*ansible_host=/,""); print $1}' inventory.ini)

echo "== 1. 백업 서버의 WAL 수신을 멈추고, db2는 DB 주소를 내려놓고 PostgreSQL 멈춤"
ansible backup -b -m command -a "systemctl stop pg-receivewal"
ansible standby -b -m command -a /usr/local/sbin/pg-release

echo "== 2. 이 Mac이 기억하는 $DB_IP 의 위치 지우기 (Mac 비밀번호를 물을 수 있음)"
sudo arp -d "$DB_IP" 2>/dev/null || true

echo "== 3. db1 VM 켜기"
"$UTMCTL" start db1 || true
ansible db -m ansible.builtin.wait_for_connection -a "timeout=120"
ansible db -b -m command -a "{{ pg_bin }}/pg_isready -t 60"

echo "== 4. 앱, 백업, 감시 서버가 $DB_IP 를 다시 찾게 함"
ansible app,backup,monitor -b -m command -a "ip neigh flush to $DB_IP"

echo "== 5. db2가 DB 서버였던 동안의 백업과 WAL을 옆으로 치우고, db1에서 WAL 수신 재개"
ansible backup -b -m command -a "runuser -u pgbackup -- /usr/local/bin/pg-backup-setaside"
ansible backup -b -m command -a "systemctl start pg-receivewal"

echo "== 6. db2를 대기 서버로 다시 만들기"
ansible-playbook standby.yml

echo "== 7. 앱 재시작 (승격 동안 db2에 붙었던 연결 정리)"
ansible app -b -m command -a "systemctl restart drimflow"

echo "== 8. 되돌린 db1에서 새 베이스 백업"
ansible-playbook rebackup.yml
echo "되돌리기 끝"
