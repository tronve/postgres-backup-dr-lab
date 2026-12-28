# 파일 설명과 사용법

[README](../README.md)에서 줄인 내용의 전체입니다.

## 파일

| 파일 | 내용 |
| --- | --- |
| `inventory.ini` | 서버 목록 (그룹 `db`, `backup`, `app`, `monitor`, `standby`) |
| `group_vars/all/main.yml` | 공통 변수 (버전, 경로, 보관 개수) |
| `group_vars/all/firewall.yml` | 서버끼리 허용하는 연결의 표, SSH로 들어올 수 있는 계정. `access.yml`이 읽음 |
| `group_vars/all/logging.yml` | 접속기록의 보관 기간, 받는 포트, 알림 기준 횟수 |
| `group_vars/all/secret.yml` | 복제 계정과 앱 계정 비밀번호, 서버의 sudo 비밀번호, 알림 웹훅 주소. Git에 올리지 않음 (`.gitignore`) |
| `files/drimflow-demo.jar` | 앱 실행 파일. 따로 빌드해서 넣으며 Git에 올리지 않음 |
| `roles/backup_monitor/files/pg-monitor` | 백업 서버에서 30초마다 도는 점검. 이상이 이어지면 웹훅으로 알림, 결과를 지표 파일로도 씀 |
| `roles/monitoring/files/grafana-dashboard.json` | 감시 서버의 Grafana 대시보드 "DB 재해 복구 실습" |
| `roles/monitoring/templates/` | 감시 서버의 Prometheus 수집 설정, 알림 규칙, Alertmanager 설정 |
| `secrets/` | 감시용 DB 계정과 Grafana 관리자 비밀번호. 처음 실행할 때 무작위로 만들어지며 Git에 올리지 않음 |
| `site.yml` | 모든 서버의 전체 구성. 어느 서버에 어떤 역할을 어떤 순서로 적용하는지만 적혀 있음 |
| `roles/` | 구성을 나눈 역할 19개. 역할마다 하는 일(`tasks/`), 서버에 놓을 파일(`files/`, `templates/`), 바뀌었을 때의 재시작(`handlers/`)이 함께 있음 |
| `.github/workflows/ci.yml`, `ci/` | 올릴 때마다 도는 자동 검사와 거기에 쓰는 파일 ([아래](#자동-검사)) |
| `requirements.yml` | `ansible-core`에 들어 있지 않은 모듈 목록 |
| `access.yml` | 접근통제. SSH는 키와 정한 계정만, 방화벽은 표에 있는 연결만. 한 대씩 적용하며 새 로그인이 안 되면 90초 안에 스스로 풀림. `site.yml`의 마지막에 불림 |
| `logging.yml` | 접속기록. DB 접속과 끊김, SSH와 sudo, 방화벽이 막은 연결을 남기고 mon1에도 모아 365일 보관. `site.yml`이 부름 |
| `files/authlog-watch` | mon1에서 모은 기록의 실패한 시도를 세어 지표로 내보냄. Prometheus가 이 횟수로 알림 |
| `accounts.yml` | 새로 정하는 OS 비밀번호의 기준 (10자 이상, 2종류 이상). `site.yml`이 부름 |
| `revoke-account.yml` | 계정 회수. 한 계정을 모든 서버와 DB에서 막고 `compliance/revocations/`에 기록을 남김 |
| `files/make-db-cert`, `roles/db_tls`, `roles/db_ca` | DB 접속 암호화. Mac에서 인증서를 만들어 DB 서버에 두고, 접속하는 서버에는 확인용 CA 인증서를 둠 |
| `db-tls-only.yml` | 암호화하지 않은 원격 DB 접속을 막음. 암호화하지 않은 접속이 남아 있으면 막지 않고 멈춤. `site.yml`이 부름 |
| `files/make-backup-key`, `roles/base_backup/files/pg-backup-encrypt` | 백업 암호화(age, Mac에 `brew install age` 필요). 키는 Mac에서 만들고 backup1에는 공개 키만 둠. 베이스 백업은 받으면서 바로, WAL은 다 받은 파일을 1분마다 압축하고 암호화 |
| `offsite/main.tf` | 다른 장소의 사본을 둘 AWS S3 저장소와 올리기 전용 계정 (Terraform) |
| `files/make-offsite-key` | 올리기 전용 계정의 액세스 키를 만들어 `secrets/offsite.json`에 저장 |
| `roles/backup_offsite/files/pg-offsite-sync` | 백업 서버에서 1분마다 암호화한 백업과 WAL을 S3에 올림. 지금 유효한 파일의 목록과 지문을 `manifest.txt`로 함께 올림 |
| `files/offsite-fetch`, `offsite-test.yml` | S3의 사본을 내려받아 지문을 확인하고, db2의 빈 폴더에 임시로 되살려 지금 DB와 비교 |
| `patch.yml`, `tasks/cluster-health.yml` | 패치. 서버 한 대씩 전체가 정상인지 확인하고 업데이트하고 필요하면 재부팅. 기록은 `compliance/patches/` |
| `cve-scan.yml`, `files/cve-report` | 설치된 Ubuntu 패키지를 공개된 취약점(CVE) 자료와 비교. 서버에서는 패키지 목록만 읽어 오고 비교는 Mac에서 grype로 함. 결과는 `compliance/reports/cve-<시각>.md` |
| `docs/key-management.md`, `docs/recovery-objectives.md` | 비밀의 위치와 바꾸는 방법, 복구 목표 시간과 허용 손실 |
| `audit.yml`, `compliance/` | ISMS-P 인증 기준 25개 항목을 직접 정한 확인 기준으로 자체 점검하고 보고서를 남김 ([설명](../compliance/README.md)) |
| `restore.yml`, `files/pg-restore-wal` | 백업 서버의 암호화한 베이스 백업과 WAL로 DB 서버 복구. 키가 없거나 맞지 않으면 데이터를 지우기 전에 멈춤 |
| `template.yml` | DB 서버 견본 VM 만들기 (PostgreSQL 패키지, 시계 설정, 고정 IP만. 구성과 데이터는 넣지 않음) |
| `update-template.sh` | 견본 VM에 필요한 패키지와 밀린 업데이트를 넣기. db1을 끄고 견본을 고친 뒤 db1을 다시 켬 |
| `recover.sh` | DB 서버가 사라졌을 때의 복구 전체를 순서대로 실행하고 구간별 시간을 기록 |
| `resume.yml` | 복구 뒤 WAL 수신을 되살리고, 실제로 흐르는 것을 확인한 다음 앱 재시작 |
| `rebackup.yml` | 복구한 서버에서 새 베이스 백업 받기 |
| `drill-kill.sh` | 훈련용 사고. 승인 대기 주문을 넣고 db1 VM을 강제 종료한 뒤 삭제 |
| `drill-order.yml`, `drill-verify.yml` | 훈련용 주문 넣기, 그 주문이 복구 뒤 정확히 한 번 이어지는지 확인 |
| `standby.yml` | 대기 서버 db2를 db1에서 처음부터 다시 받아 실시간으로 따라 쓰게 만들기 |
| `sync-mode.yml` | 동기 복제 켜고 끄기 (`-e sync=on` / `-e sync=off`) |
| `roles/drimflow_app/files/drill-load` | 앱 서버에 깔리는 훈련용 부하 도구. 번호를 붙인 쓰기를 계속 보내고 결과(끊긴 시간, 실패, 잃은 쓰기)를 정리. `latency`로 커밋 시간 측정 |
| `drill-load-run.sh` | 쓰기가 들어오는 중의 사고 훈련. `failover`(db1 강제 종료 뒤 db2 승격) 또는 `restore`(db1 삭제 뒤 `recover.sh`) |
| `roles/drimflow_app/files/drill-flow` | 앱 서버에 깔리는 주문 부하 도구. 주문을 계속 넣고 결과(접수가 끊긴 시간, 실행 상태, 잃은 주문, 재고와 끝난 실행 수 비교, 끝나지 않은 실행의 단계별 기록)를 정리 |
| `drill-flow-run.sh` | 워크플로 실행 중의 사고 훈련. `failover` 또는 `restore`, 부하를 멈춘 뒤 남은 RUNNING을 지켜보고 남으면 앱 재시작 |
| `failback.sh` | 승격 훈련 뒤 원래 구성으로 되돌리기 (db2에 승격 뒤 들어온 쓰기는 버리고, 그동안의 백업과 WAL은 백업 서버의 `discarded/`로 옮긴 뒤 새 베이스 백업) |
| `k8s.yml`, `k8s/inventory.ini` | 앱을 Kubernetes에 올릴 서버 k8s1 구성. k3s, 앱 이미지, DB 비밀번호, ArgoCD. 필요할 때만 켜는 서버라 목록을 따로 둠 ([아래](#kubernetes에-올리기)) |
| `k8s/chart/` | 앱의 Helm 차트. 배포할 버전은 `values.yaml`의 `image.tag` |
| `k8s/argocd/application.yaml` | ArgoCD가 이 저장소 `main`의 `k8s/chart`를 k8s1에 그대로 맞추게 하는 설정 |
| `aws/*.tf`, `aws/ecr/` | AWS의 네트워크, 클러스터, DB, 로드 밸런서, 기록 (Terraform). 이미지 저장소는 따로 두어 나머지를 지워도 남음 ([아래](#aws에-올리기)) |
| `aws/deploy.sh`, `k8s/chart/values-aws.yaml` | 켜 둔 AWS에 DB 계정, ArgoCD, 앱, 주문 흐름을 올림. 중간에 멈추면 다시 실행해도 됨 |
| `aws/drill.sh` | AWS에서 DB(`db`), 앱 서버(`node`), 가용 영역(`az`)을 멈추고 주문이 이어지는지 재기 |
| `aws/breach.sh`, `aws/db-only-app.yaml` | 앱 하나가 뚫렸다고 보고 8가지를 해 보기, 다른 네임스페이스가 DB로 나가지 못하게 막는 규칙 |
| `aws/rotate-db-password.sh` | AWS에서 앱의 DB 비밀번호를 바꾸고 옛 비밀번호가 거절되는지 확인 |
| `aws/leftovers.sh` | `terraform destroy` 뒤에 돈이 나가는 것이 남았는지 세기 |
| `k8s-rollout-drill.sh` | 주문을 넣으면서 커밋으로 버전을 올리거나 되돌리는 훈련 |
| `drills/` | 훈련 기록. 한 번 실행할 때마다 구간별 시간과 확인 결과가 파일 하나로 남음 |

`site.yml`이 만드는 것 (적용하는 순서):

| 서버 | 역할 | 하는 일 |
| --- | --- | --- |
| 모든 서버 | `chrony` | 시계가 1초 넘게 어긋나면 언제든 한 번에 맞춤 |
| 모든 서버 | `node_exporter` | 지표를 내보냄 |
| 백업 서버 | `backup_server` | 도구 설치, `pgbackup` 계정, 보관 폴더, `.pgpass` |
| DB 서버 | `postgres_primary` | PostgreSQL 17, 방식 A(rsync 아카이빙), 방식 B용 접속 허용과 복제 계정, 대기 서버의 복제 접속 허용, 복제 슬롯이 붙잡는 WAL 상한 2GB |
| DB 서버 | `postgres_accounts` | 앱 전용 DB와 계정, 감시 전용 읽기 계정 `pgmon`. 각각 앱 서버와 감시 서버에서의 접속만 허용 |
| 백업 서버 | `wal_receiver` | 복제 슬롯과 `pg_receivewal` 서비스 (방식 B) |
| 백업 서버 | `base_backup` | 암호화한 베이스 백업 스크립트와 매일 03:00 타이머, 받은 WAL을 암호화하는 1분 타이머 |
| 백업 서버 | `backup_prune` | 청소 스크립트와 매일 03:30 타이머 (최근 3개 보관, 그보다 앞선 WAL 삭제) |
| 백업 서버 | `backup_offsite` | 다른 장소(S3)에 올리는 스크립트와 1분 타이머 (`secrets/offsite.json`이 있을 때만) |
| 백업 서버 | `backup_monitor` | 점검 스크립트 `pg-monitor`와 30초 타이머, 알림 설정, 점검 결과 지표 |
| 앱 서버 | `drimflow_app` | Java 21, 실행 전용 사용자, 실행 파일, DB 접속 정보, systemd 서비스, 훈련용 부하 도구 `drill-load`와 `drill-flow` |
| 감시 서버 | `monitoring` | Prometheus, Alertmanager, postgres_exporter(Ubuntu 저장소), Grafana(Grafana 저장소), 알림 규칙, 대시보드 |
| 대기 서버 | `postgres_standby` | PostgreSQL 17, db1을 따라 쓰는 설정(슬롯 `db2_standby`), 승격 스크립트 `pg-takeover`(승격 뒤 DB 주소 .12를 넘겨받고 백업용 복제 슬롯을 만듦. 백업 서버가 저절로 이어서 받음)와 내려놓기 스크립트 `pg-release` |
| DB, 대기 | `db-tls-only.yml` | 암호화한 접속만 받기 |
| 모든 서버 | `accounts.yml` | 비밀번호 기준 |
| 모든 서버 | `logging.yml` | 접속기록. rsyslog로 mon1의 `/var/log/remote/<서버>/`에 모음 |
| 모든 서버 | `access.yml` | 접근통제. SSH 설정, 10분 입력 없으면 끊기, 방화벽 |

`k8s.yml`이 쓰는 역할: `k3s_server`(k3s 설치), `k8s_app`(앱 이미지, 비밀번호와 인증서, ArgoCD).

여러 역할이 같이 쓰는 역할: `pgdg`(PostgreSQL 공식 저장소의 패키지), `db_tls`(DB 서버 인증서), `db_ca`(접속하는 쪽이 확인할 CA 인증서), `postgres_handlers`(PostgreSQL 재시작과 다시 읽기).

## 자동 검사

GitHub에 올릴 때마다 `.github/workflows/ci.yml`이 돕니다. 서버에는 접속하지 않고 비밀 값도 쓰지 않습니다.

| 검사 | 보는 것 |
| --- | --- |
| Ansible 문법과 규칙 | 모든 플레이북의 문법, `ansible-lint`의 가장 엄격한 묶음(production). 끈 규칙은 하나이고, 한 곳만 예외인 것은 그 줄에 이유를 적음 |
| 스크립트와 서버에 놓일 파일 | 서버에 놓일 파일을 가짜 비밀 값으로 실제처럼 만든 뒤 ShellCheck, Python 오류 검사, `promtool`과 `amtool`로 설정 검사 |
| 알림 규칙 시험 | 가짜 지표를 넣어 정한 시간에 알림이 울리는지, 그 전이나 잠깐 끊긴 때는 울리지 않는지 (`ci/alert-rules.test.yml`) |
| Kubernetes 배포 설정 | Helm 차트의 문법, 만들어지는 설정이 Kubernetes의 정의와 맞는지(kubeconform), 앱이 둘 이상 뜨는 설정이 아닌지 |
| Terraform | 형식과 문법. AWS에는 접속하지 않음 |
| 비밀 값 | 지난 커밋 전부에서 비밀번호와 키 모양을 찾음 (Gitleaks) |

자동 검사는 파일이 올바른지까지만 봅니다. 서버에 실제로 적용되는지와 복구가 되는지는 훈련으로 확인합니다.

Mac에서 똑같이 돌리기:

```bash
pip install -r ci/requirements.txt
ansible-lint
ansible-playbook -i inventory.ini -i k8s/inventory.ini ci/render.yml -e @ci/fake-vars.yml   # ci/rendered/<서버>/ 에 만들어짐
promtool test rules ci/alert-rules.test.yml             # promtool은 brew install prometheus
```

## 사용법

준비: VM 5대(app1, db1, backup1, mon1, db2)에 Ubuntu Server 설치, 고정 IP, Mac의 SSH 공개 키 등록. `inventory.ini`의 주소와 사용자를 환경에 맞게 수정. 앱 실행 파일은 [DrimFlow](https://github.com/Drimsys-Workflow-Team5/drimflow) 저장소의 `backend`에서 `./gradlew :drimflow-demo:bootJar -x test`로 만들어 `files/drimflow-demo.jar`로 복사.

```bash
# 비밀번호 만들기 (한 번만)
printf 'repl_password: "%s"\n' "$(openssl rand -hex 16)" > group_vars/all/secret.yml
printf 'app_db_password: "%s"\n' "$(openssl rand -hex 16)" >> group_vars/all/secret.yml

ansible all -m ping              # 연결 확인
ansible-playbook site.yml -K     # 전체 구성 (-K: sudo 비밀번호 입력)
```

sudo 비밀번호를 매번 묻지 않게 하려면 `group_vars/all/secret.yml`에 `ansible_become_password: "..."` 한 줄을 직접 추가합니다. 그러면 `-K`를 빼도 됩니다. `recover.sh`는 중간에 멈추지 않아야 하므로 이 줄이 있어야 실행됩니다.

알림을 받으려면 같은 파일에 `alert_webhook_url: "..."`(Discord나 Slack의 웹훅 주소) 한 줄을 추가하고 `ansible-playbook site.yml --limit backup`을 실행합니다. 주소가 없으면 점검 결과는 백업 서버의 기록(`/var/lib/pg-monitor/events.log`)에만 남습니다.

감시 서버의 화면은 `http://192.168.64.15:3000`(Grafana, 아이디 `admin`, 비밀번호는 `secrets/grafana_admin_password`)과 `http://192.168.64.15:9090`(Prometheus)입니다. Alertmanager도 같은 `alert_webhook_url`로 알립니다.

서버끼리 새 연결이 필요하면 `group_vars/all/firewall.yml`의 표에 한 줄을 더하고 `ansible-playbook access.yml`을 실행합니다. 표에 없는 들어오는 연결은 모두 막힙니다. Mac에서 어느 서버에도 SSH로 들어갈 수 없게 되면 UTM의 VM 창에서 로그인해 `sudo ufw disable`로 풀 수 있습니다.

접속기록은 mon1의 `/var/log/remote/<서버>/`에 `auth.log`(SSH, sudo), `db.log`(DB 접속), `firewall.log`(막힌 연결)로 모입니다. 알림을 받으면 여기서 출발지와 계정을 찾습니다:

```bash
ansible monitor -b -m command -a "tail -n 20 /var/log/remote/db1/auth.log"
```

계정을 더하거나 뺄 때는 `compliance/controls.yml`의 승인 목록(`approved`)을 먼저 고쳐 커밋합니다. 목록과 실제가 다르면 `audit.yml`에서 실패로 나옵니다. 떠난 사람의 계정은 목록에서 뺀 뒤 회수합니다:

```bash
ansible-playbook revoke-account.yml -e account=<계정 이름>
```

DB 계정은 데이터와 함께 백업됩니다. 회수하기 전의 백업으로 복구하면 막았던 DB 계정이 되살아나므로, 복구한 뒤에는 `audit.yml`로 승인 목록과 비교하고 필요하면 회수를 다시 실행합니다.

밀린 업데이트는 서버 한 대씩 적용합니다. 감시, 백업, 앱, 대기, DB 순서이고, 전체가 정상이 아니면 다음 서버로 넘어가지 않습니다. 앱 서버와 DB 서버를 재부팅하는 동안은 서비스가 잠깐 끊깁니다:

```bash
ansible-playbook patch.yml
```

설치된 패키지에 알려진 취약점이 있는지 확인합니다. Mac에 grype가 필요합니다(`brew install grype`). 고칠 수 있는 것이 나오면 `patch.yml`을 실행하고 다시 확인합니다:

```bash
ansible-playbook cve-scan.yml
```

백업 사본을 다른 장소(AWS S3)에도 두려면 Mac에 AWS CLI(2.32 이상)와 Terraform이 필요합니다. `secrets/offsite.json`이 없으면 이 기능은 꺼져 있고 나머지는 그대로 동작합니다:

```bash
aws login --profile lab                       # 브라우저로 로그인 (몇 시간 뒤 저절로 끝남)
terraform -chdir=offsite init
terraform -chdir=offsite apply                # 저장소와 올리기 전용 계정 만들기
./files/make-offsite-key                      # 액세스 키를 secrets/offsite.json에 저장
ansible-playbook site.yml --limit backup      # backup1이 1분마다 올리기 시작
ansible-playbook offsite-test.yml             # S3의 사본만으로 되살아나는지 확인 (서비스는 건드리지 않음)
```

S3의 사본은 올린 지 90일이 지나면 지워지고, 아직 쓰는 파일은 30일마다 다시 올라갑니다. 서버를 90일 넘게 꺼 두면 S3의 사본은 비게 되고, 다시 켜면 새로 올라갑니다.

데이터 복구만 따로 실행:

```bash
ansible-playbook restore.yml -K -e wal_source=stream   # 방식 B의 WAL로 복구
ansible-playbook restore.yml -K -e wal_source=push     # 방식 A의 WAL로 복구
```

DB 서버가 통째로 사라졌을 때:

```bash
./recover.sh
```

백업을 푸는 키(`secrets/backup-age.key`)가 있어야 합니다. 없으면 따로 보관한 사본을 먼저 돌려놓습니다([키 관리](key-management.md)).

`recover.sh`가 하는 일:

1. 백업 서버의 WAL 수신 중지 (복구가 끝날 때까지 보관 폴더를 건드리지 않게)
2. 견본 VM `db1-template`을 복제해 새 db1을 켜고 SSH 접속 확인
3. `site.yml --limit db`로 서버 구성
4. `restore.yml -e wal_source=stream`으로 데이터 복구
5. `resume.yml`: 복구용 설정 정리, 복제 슬롯 다시 만들기, WAL 수신 재개와 확인, 그다음 앱 재시작
6. 훈련이면 `drill-verify.yml`로 주문 확인 (여기까지가 서비스 재개)
7. `rebackup.yml`로 새 베이스 백업 (여기까지가 정상화)

견본 VM은 한 번 만들어 꺼 둡니다. UTM에서 `db1-template`이라는 이름으로 Ubuntu Server를 새로 설치하고 SSH 공개 키를 등록한 뒤:

```bash
ansible-playbook template.yml -K -i "<설치 직후의 임시 IP>," -u <사용자> --private-key <SSH 키>
```

`template.yml`에 패키지가 늘었거나 `patch.yml`로 서버를 업데이트했으면 견본도 맞춥니다. 하지 않아도 복구는 되지만, 빠진 패키지를 그때 내려받느라 느려지고 복구한 서버가 옛 패키지로 올라옵니다. 견본은 db1과 주소가 같아서 그동안 db1을 끄므로 서비스가 몇 분 끊깁니다:

```bash
./update-template.sh
```

훈련 (db1 VM을 실제로 지웁니다):

```bash
./drill-kill.sh && ./recover.sh
```

알아채는 시간까지 재려면 `./drill-kill.sh`만 실행하고, Discord에 첫 알림이 온 것을 본 뒤에 `./recover.sh`를 실행합니다. 기록 끝에 두 감시(`pg-monitor`, 감시 서버)가 각각 사고 몇 초 뒤에 알렸는지가 남습니다.

쓰기가 들어오는 중의 사고 훈련 (실험 7):

```bash
ansible-playbook standby.yml                  # db2를 대기 서버로 (site.yml 뒤 한 번, 복원 훈련 뒤마다)
ansible-playbook sync-mode.yml -e sync=on     # 동기 복제 켜기 (끄기는 sync=off)
caffeinate -i ./drill-load-run.sh failover    # db1 강제 종료, db2 승격
./failback.sh                                 # 원래 구성으로 (Mac 비밀번호를 물을 수 있음)
caffeinate -i ./drill-load-run.sh restore     # db1 삭제, 백업에서 복구 (db1 VM을 실제로 지웁니다)
ansible-playbook standby.yml                  # 복구한 db1에 db2를 다시 붙임
```

`caffeinate -i`는 훈련 도중 Mac이 잠들어 VM이 멈추지 않게 합니다. 결과는 `drills/<시각>-<방식>.log`에 남습니다.

워크플로 실행 중의 사고 훈련 (실험 8):

```bash
caffeinate -i ./drill-flow-run.sh failover    # 주문을 넣는 중에 db1 강제 종료, db2 승격
cat "$(ls -t drills/*-flow-failover.log | head -n 1)"
./failback.sh                                 # 결과를 확인한 뒤에 되돌리기
```

`WORKERS=8 caffeinate -i ./drill-flow-run.sh failover`처럼 줄 수를 늘리면 사고 순간 진행 중인 주문이 많아져, 드물게 나는 어긋남을 적은 횟수로 찾을 수 있습니다(실험 9).

결과는 `drills/<시각>-flow-<방식>.log`에 남습니다. 앱 서버에서 `drill-flow report <사고 직전 주문 번호>`로 다시 낼 수 있지만, `failback.sh` 뒤에는 승격 뒤의 기록이 사라집니다.

## Kubernetes에 올리기

준비: VM `k8s1`(192.168.64.17, 메모리 4GB, 디스크 25GB)에 Ubuntu Server를 설치하고 SSH 공개 키를 등록합니다. 올릴 버전마다 앱 실행 파일을 `files/drimflow-demo-<버전>.jar`로 둡니다. 이 파일로 만든 이미지는 k8s1에만 두고 밖의 저장소에 올리지 않습니다.

```bash
ansible-playbook site.yml --limit app,db,standby                       # DB가 k8s1의 접속을 받게, 훈련 도구도 최신으로
ansible-playbook -i inventory.ini -i k8s/inventory.ini k8s.yml         # k3s, 이미지, 비밀번호, ArgoCD
ansible app -b -m systemd -a "name=drimflow state=stopped"             # app1의 앱 끄기 (같은 DB에 한 대만 실행할 수 있음)
ansible -i inventory.ini -i k8s/inventory.ini k8s -b -m command -a "k3s kubectl -n drimflow get pods"
```

앱은 `http://192.168.64.17:30080`에 뜨고 Mac과 app1에서만 닿습니다(`values.yaml`의 `allowFrom`). ArgoCD 화면은 밖으로 열지 않았으므로 SSH로 이어서 봅니다:

```bash
ssh -t -L 8443:localhost:8443 tronve@192.168.64.17 sudo k3s kubectl -n argocd port-forward svc/argocd-server 8443:443
```

버전을 올리고 되돌리는 훈련 (실험 10):

```bash
./k8s-rollout-drill.sh 1.4.1-SNAPSHOT    # image.tag를 바꾼 커밋을 올리고 지켜봄
./k8s-rollout-drill.sh revert            # 그 커밋을 되돌린 커밋을 올리고 지켜봄
```

끝나면 k8s1을 끄고 app1의 앱을 다시 켭니다: `ansible app -b -m systemd -a "name=drimflow state=started"`

## AWS에 올리기

같은 앱을 서울 리전의 가용 영역 두 곳에 배포합니다. 켜져 있는 동안 시간당 약 0.41달러가 나가므로 쓸 때만 켜고 끝나면 지웁니다. `aws/ecr`(이미지 저장소)만 켜 둡니다.

준비: `aws login --profile deploy`, `kubectl`, 비공개 저장소(ECR)에 올린 이미지, DrimFlow의 흐름 파일 `aws/order-demo.json`(Git에는 없음). 앱에는 로그인이 없으므로 로드 밸런서는 내 IP만 받습니다. IP가 바뀌면 첫 줄부터 다시 합니다.

```bash
cd aws
echo "my_ip = \"$(curl -4s https://checkip.amazonaws.com)/32\"" > terraform.tfvars
terraform apply     # 네트워크, DB, 클러스터, 로드 밸런서 (약 20분)
./deploy.sh         # DB 계정, ArgoCD, 앱, 주문 흐름

./drill.sh db       # DB를 대기 쪽으로 넘기기 (node: 앱 서버 끄기, az: 가용 영역 한 곳 끊기)
./breach.sh         # 앱 하나가 뚫렸다고 보고 어디까지 닿는지
./rotate-db-password.sh   # DB 비밀번호 바꾸기 (앱이 다시 켜지는 1분쯤 주문을 받지 못함)

terraform destroy   # 끝나면 모두 지우기
./leftovers.sh      # 돈이 나가는 것이 남았는지 확인 (모두 0)
```

앱의 버전은 `k8s/chart/values-aws.yaml`의 `image.tag`를 바꾼 커밋을 올려 바꿉니다.

## 예전 순서

손으로 하던 예전 순서는 태그 `drill-1-manual`의 README에 있습니다.
