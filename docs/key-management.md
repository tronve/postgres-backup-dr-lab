# 키와 비밀번호 관리

이 실습에서 쓰는 비밀이 어디에 있고, 누가 읽을 수 있고, 어떻게 바꾸는지 적습니다. 값은 적지 않습니다.
원본은 모두 관리하는 Mac에 있고 Git에는 올라가지 않습니다(`.gitignore`). 서버에는 그 서버가 쓰는 것만 있습니다.

## 목록

| 비밀 | 쓰는 곳 | 원본 (Mac) | 서버의 사본 |
| --- | --- | --- | --- |
| 관리용 SSH 키 | Mac에서 모든 서버로 접속 | `~/.ssh/id_ed25519_lab` | 공개 키만 (`tronve`의 `authorized_keys`) |
| WAL 전송용 SSH 키 | db1이 backup1의 `pgbackup`으로 WAL 전송 | 없음 (db1에서 만들어짐) | db1 `/var/lib/postgresql/.ssh/id_ed25519` (600 postgres) |
| 복제 계정 비밀번호 | backup1과 db2가 DB에 접속 | `group_vars/all/secret.yml`의 `repl_password` | backup1 `/home/pgbackup/.pgpass`, db2 `/var/lib/postgresql/.pgpass` (600) |
| 앱 DB 계정 비밀번호 | 앱이 DB에 접속 | `secret.yml`의 `app_db_password` | app1 `/etc/drimflow.env` (600) |
| DB 인증 기관(CA)의 개인 키 | DB 서버 인증서에 서명. 가진 사람은 가짜 DB 서버를 진짜로 보이게 할 수 있음 | `secrets/db-tls/ca.key` | 없음 (인증서 `ca.crt`만 모든 서버에, 비밀 아님) |
| DB 서버 인증서의 개인 키 | DB 접속 암호화 | `secrets/db-tls/db1.key`, `db2.key` | db1, db2 `/etc/postgresql/17/main/server.key` (600 postgres) |
| 백업을 푸는 개인 키 | 암호화한 베이스 백업과 WAL을 풀 때. **잃으면 백업을 풀 방법이 없음** | `secrets/backup-age.key`와 따로 보관한 사본 | 평소에는 없음. backup1에는 암호화만 할 수 있는 공개 키만 있고(`/etc/pg-backup/recipient.txt`, 비밀 아님), 복구하는 동안만 db1의 메모리(`/run/pg-restore/key`)에 있다가 지워짐 |
| S3 올리기 전용 액세스 키 | backup1이 암호화한 백업을 AWS S3에 올림. 올리기만 할 수 있고 목록 보기, 내려받기, 지우기는 할 수 없음 | `secrets/offsite.json` | backup1 `/etc/pg-backup/offsite.json` (600 pgbackup) |
| 감시 DB 계정 비밀번호 | mon1이 DB 지표 수집 | `secrets/monitor_db_password` | mon1 `/etc/default/prometheus-postgres-exporter` (600) |
| Grafana 관리자 비밀번호 | 감시 화면 로그인 | `secrets/grafana_admin_password` | mon1 `/etc/default/grafana-server` (640) |
| sudo 비밀번호 | Ansible이 서버에서 관리자 작업 | `secret.yml`의 `ansible_become_password` | 없음 (서버에는 해시만) |
| 알림 웹훅 주소 | Discord로 알림. 아는 사람은 누구나 글을 쓸 수 있음 | `secret.yml`의 `alert_webhook_url` | backup1 `/etc/pg-monitor.env` (600), mon1 `/etc/prometheus/alertmanager-discord-url` (640) |

서버 사본의 권한은 `audit.yml`(2.5.4-a, 2.7.2-b)이 점검할 때마다 확인합니다.

## 바꾸는 때

- 노출됐거나 노출이 의심되면 바로. 화면 공유, 채팅, 커밋에 값이 보인 경우도 포함
- 그 비밀을 알던 사람이 떠날 때. 계정 회수(`revoke-account.yml`)와 함께
- 서버를 잃어버리거나 침해됐을 때, 그 서버에 있던 것 모두
- 위에 해당하지 않아도 1년에 한 번

## 바꾸는 방법

**DB 계정 비밀번호 (복제, 앱).** 새 값은 `openssl rand -hex 16`으로 만듭니다. 이미 붙어 있는 접속은 끊기지 않지만, 1과 2 사이에 새로 접속하면 거부되므로 이어서 합니다.

1. db1에서 바꿉니다. `\password`는 값을 화면과 기록에 남기지 않습니다. 계정은 `replicator`, `drimflow` 중 바꿀 것을 적습니다. db2에는 복제로 전달됩니다.
   ```bash
   ssh -t -i ~/.ssh/id_ed25519_lab tronve@192.168.64.12 "cd /tmp && sudo -u postgres psql -c '\password replicator'"
   ```
2. Mac의 `secret.yml`에 같은 값을 넣고 쓰는 서버에 나눠 줍니다. 복제 계정은 `--limit backup:standby`, 앱 계정은 `--limit app`입니다. 앱은 이때 재시작합니다.
   ```bash
   ansible-playbook site.yml --limit backup:standby
   ```
3. 새 비밀번호로 접속되는지 확인합니다. 복제 계정은 `ansible backup -b -m command -a "systemctl restart pg-receivewal"` 뒤에 `ansible-playbook audit.yml`의 2.9.3-c가 통과해야 합니다.

`site.yml`은 이미 있는 DB 계정의 비밀번호를 바꾸지 않습니다. 그래서 `secret.yml`만 고치면 서버의 사본만 바뀌어 접속이 거부됩니다. 반드시 1을 먼저 합니다.

**감시 DB 계정.** `secrets/monitor_db_password`의 값을 바꾸고, 1과 같은 방법으로 `pgmon`에 같은 값을 넣은 뒤 `ansible-playbook site.yml --limit monitor`를 실행합니다.

**DB 서버 인증서.** 825일 동안 유효하고, `site.yml`을 실행할 때 30일 안에 끝나는 것이 있으면 새로 만들어 넣습니다. 바로 바꾸려면 Mac에서 `secrets/db-tls/db1.crt`를 다른 이름으로 옮기고 `ansible-playbook site.yml --limit db`를 실행합니다(대기 서버는 `db2.crt`, `--limit standby`). DB는 설정만 다시 읽어 접속이 끊기지 않습니다. 끝나는 날은 `openssl x509 -enddate -noout -in secrets/db-tls/db1.crt`로 봅니다.

**DB 인증 기관(CA).** 10년 동안 유효합니다. 바꾸면 접속하는 모든 서버가 새 CA를 알아야 하므로 `secrets/db-tls` 폴더를 다른 이름으로 옮기고 `ansible-playbook site.yml`을 전체 실행합니다. 서버마다 순서대로 바뀌는 몇 분 동안 새로 붙는 접속이 거부될 수 있습니다.

**백업 키.** `./files/make-backup-key secrets/backup-age.key --rotate`로 새 키를 덧붙이고 `ansible-playbook site.yml --limit backup`을 실행합니다. 그 뒤의 백업은 새 키로 암호화됩니다. 옛 키는 같은 파일에 남겨 두어야 옛 백업을 풀 수 있고, 복구는 두 키를 모두 써 봅니다. 개인 키가 노출돼서 바꾼 경우에는 옛 키로 암호화한 백업도 노출된 것으로 보고, 새 베이스 백업을 받은 뒤 옛 백업을 지웁니다. 바꾼 뒤에는 사본도 새로 보관합니다.

**S3 올리기 전용 키.** `aws login --profile lab`으로 로그인한 뒤 `./files/make-offsite-key --rotate`를 실행하고 `ansible-playbook site.yml --limit backup`으로 새 키를 넣습니다. `ansible-playbook audit.yml`의 2.9.3-e가 통과하면, 스크립트가 알려 준 명령으로 옛 키를 지웁니다. 키가 노출됐다면 순서를 바꿔 옛 키부터 지웁니다. 누가 사본을 덮어썼어도 옛 버전이 30일 동안 남아 있습니다.

**Grafana 관리자.** 설정의 값은 처음 켤 때만 쓰입니다. 화면의 프로필에서 바꾸고 `secrets/grafana_admin_password`에 같은 값을 적습니다.

**관리용 SSH 키.** 새 키를 만들어 모든 서버에 넣고, 새 키로 들어가지는지 확인한 다음에 옛 키를 뺍니다. 순서를 바꾸면 들어갈 수 없게 됩니다.

1. `ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_lab_new`
2. `ansible all -m ansible.posix.authorized_key -a "user=tronve key='{{ lookup('file', '~/.ssh/id_ed25519_lab_new.pub') }}'"`
3. `ansible all -m ping -e ansible_ssh_private_key_file=~/.ssh/id_ed25519_lab_new`
4. 모두 성공하면 `inventory.ini`의 키 경로를 바꾸고, 2의 명령에 옛 공개 키와 `state=absent`를 넣어 옛 키를 뺍니다.

견본 VM에도 옛 공개 키가 들어 있습니다. 견본도 켜서 같은 순서로 바꾸지 않으면 `recover.sh`가 새 서버에 접속하지 못합니다.

**WAL 전송용 SSH 키.** db1의 키 파일 두 개(`id_ed25519`, `id_ed25519.pub`)를 다른 이름으로 옮기고 `ansible-playbook site.yml --limit db:backup`을 실행하면 새로 만들어 backup1에 등록하고, backup1에 있던 옛 공개 키는 지웁니다.

**알림 웹훅.** Discord에서 웹훅을 지우고 새로 만든 뒤, `secret.yml`을 고치고 `ansible-playbook site.yml --limit backup:monitor`를 실행합니다.

## 남은 약점

- 원본이 Mac 한 대에 평문 파일로 있습니다. 디스크 암호화(FileVault)와 Mac 로그인에 기대고 있고, Ansible Vault나 비밀 관리 서비스는 쓰지 않습니다.
- AWS 관리 권한은 키를 만들어 두지 않고 필요할 때 `aws login`으로 로그인해 씁니다. 저장소 이름(`secrets/offsite.json`)과 AWS 계정에 로그인할 방법도 Mac 밖에 있어야 사본을 내려받을 수 있습니다.
- Mac을 잃어버리면 원본도 함께 사라집니다. 백업을 푸는 키는 다시 만들 수 없으므로 비밀번호 관리 앱처럼 Mac 밖의 안전한 곳에 사본을 둡니다. DB 비밀번호는 서버에서 다시 정할 수 있지만 관리용 SSH 키가 없으면 VM 창에서 직접 로그인해야 합니다.
