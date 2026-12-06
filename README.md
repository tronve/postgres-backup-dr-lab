# postgres-backup-dr-lab

PostgreSQL 17 DB 서버가 통째로 사라져도 백업 서버와 이 저장소의 플레이북만으로 되살리는 실습입니다.
VM 3대(앱 서버, DB 서버, 백업 서버)를 Ansible로 구성하고, WAL 전송 방식 두 가지를 직접 비교한 뒤, DB 서버를 삭제하고 복구하며 시간을 쟀습니다. 마지막에는 실제 애플리케이션(워크플로 엔진 DrimFlow)을 붙여, 처리 중이던 업무가 복구 뒤에 정확히 한 번 이어지는지 확인했습니다.

## 결과 요약

| 항목 | 결과 |
| --- | --- |
| 서버 전체 삭제 후 복구 시간 (RTO) | 17분 0초 (OS 설치 15분 15초, Ansible 구성 1분 32초, 데이터 복구 13초) |
| 그때의 데이터 손실 (RPO) | 0 (삭제 직전 마지막 행까지 복구) |
| WAL 전송 방식 A (archive_command + rsync) | 같은 사고에서 42초치 손실 |
| WAL 전송 방식 B (pg_receivewal 스트리밍) | 같은 사고에서 손실 없음 |
| 데이터만 잃었을 때 복구 시간 | A, B 모두 7초 |
| 앱을 붙인 상태에서 서버 전체 삭제 | 15분 45초 뒤 서비스 재개. 승인 대기 중이던 주문이 복구 뒤 정확히 한 번 이어짐 (재고 40 → 39, 재전송은 409) |

## 구성

```mermaid
flowchart LR
  mac["Mac (제어 노드)<br/>Ansible"]
  subgraph utm["UTM Shared 네트워크 192.168.64.0/24"]
    app1["app1 (.13)<br/>DrimFlow 앱 (Java 21)"]
    db1["db1 (.12)<br/>PostgreSQL 17"]
    backup1["backup1 (.14)<br/>베이스 백업 · WAL 보관"]
  end
  mac -- SSH --> app1
  mac -- SSH --> db1
  mac -- SSH --> backup1
  app1 -- "앱 전용 계정으로 접속 (5432)" --> db1
  db1 -- "A: 닫힌 WAL 파일을 rsync로 전송 (push)" --> backup1
  backup1 -- "B: 복제 접속으로 WAL 실시간 수신 (pull)" --> db1
  backup1 -- "pg_basebackup (매일 03:00)" --> db1
```

- 호스트: Apple Silicon Mac, UTM(가상화), Ubuntu Server 26.04 LTS arm64
- app1: DrimFlow 데모 앱(Spring Boot JAR)을 systemd 서비스로 실행. 실행 전용 사용자 `drimflow`, DB 접속 정보는 `/etc/drimflow.env`(0600)
- db1: PostgreSQL 17 (PGDG 저장소), WAL 아카이빙, 복제 전용 계정, 앱 전용 DB와 계정
- backup1: PostgreSQL 클라이언트 도구만 설치. 백업 전용 계정 `pgbackup`, 보관 위치 `/srv/pgbackup/{base,wal-push,wal-stream}`

## 파일

| 파일 | 내용 |
| --- | --- |
| `inventory.ini` | 서버 목록 (그룹 `db`, `backup`, `app`) |
| `group_vars/all/main.yml` | 공통 변수 (버전, 경로, 보관 개수) |
| `group_vars/all/secret.yml` | 복제 계정과 앱 계정 비밀번호. Git에 올리지 않음 (`.gitignore`) |
| `files/drimflow-demo.jar` | 앱 실행 파일. 따로 빌드해서 넣으며 Git에 올리지 않음 |
| `site.yml` | 세 서버의 전체 구성 |
| `restore.yml` | 백업 서버의 베이스 백업과 WAL로 DB 서버 복구 |

`site.yml`이 만드는 것:

1. 백업 서버: 도구 설치, `pgbackup` 계정, 보관 폴더, `.pgpass`
2. DB 서버: PostgreSQL 17, 방식 A(rsync 아카이빙), 방식 B용 접속 허용과 복제 계정
3. 백업 서버: 복제 슬롯과 `pg_receivewal` 서비스 (방식 B)
4. 백업 서버: 베이스 백업 스크립트와 매일 03:00 타이머
5. 백업 서버: 청소 스크립트와 매일 03:30 타이머 (최근 3개 보관, 그보다 앞선 WAL 삭제)
6. DB 서버: 복제 슬롯이 붙잡는 WAL 상한 2GB
7. DB 서버: 앱 전용 DB와 계정, 실습 네트워크에서의 접속 허용
8. 앱 서버: Java 21, 실행 전용 사용자, 실행 파일, DB 접속 정보, systemd 서비스

## 사용법

준비: VM 3대에 Ubuntu Server 설치, 고정 IP, Mac의 SSH 공개 키 등록. `inventory.ini`의 주소와 사용자를 환경에 맞게 수정. 앱 실행 파일은 [DrimFlow](https://github.com/Drimsys-Workflow-Team5/drimflow) 저장소의 `backend`에서 `./gradlew :drimflow-demo:bootJar -x test`로 만들어 `files/drimflow-demo.jar`로 복사.

```bash
# 비밀번호 만들기 (한 번만)
printf 'repl_password: "%s"\n' "$(openssl rand -hex 16)" > group_vars/all/secret.yml
printf 'app_db_password: "%s"\n' "$(openssl rand -hex 16)" >> group_vars/all/secret.yml

ansible all -m ping              # 연결 확인
ansible-playbook site.yml -K     # 전체 구성 (-K: sudo 비밀번호 입력)
```

복구:

```bash
ansible-playbook restore.yml -K -e wal_source=stream   # 방식 B의 WAL로 복구
ansible-playbook restore.yml -K -e wal_source=push     # 방식 A의 WAL로 복구
```

DB 서버를 새로 만든 경우의 순서:

1. 백업 서버에서 `sudo systemctl stop pg-receivewal` (복구 재료 보존)
2. 새 서버에 Ubuntu 설치, 같은 고정 IP, SSH 키 등록
3. `ansible-playbook site.yml -K --limit db`
4. `ansible-playbook restore.yml -K -e wal_source=stream`
5. 앱 서버에서 `sudo systemctl restart drimflow`
6. 정상화: 백업 서버의 옛 백업과 WAL 비우기, DB에서 `ALTER SYSTEM RESET ALL` 후 재시작, `ansible-playbook site.yml -K`, 새 베이스 백업

## 실험 1: WAL 전송 방식 비교

1초에 한 행씩 넣는 중에 PostgreSQL을 강제 종료(KILL)하고 데이터 폴더를 치운 뒤, 같은 베이스 백업에 각 방식의 WAL만 이어 붙여 복구했습니다.

| | A: push | B: pull |
| --- | --- | --- |
| 도구 | `archive_command` + rsync | `pg_receivewal` + 복제 슬롯 |
| 접속 방향 | DB 서버 → 백업 서버 | 백업 서버 → DB 서버 |
| 사고 직전까지 저장된 행 | 207 | 207 |
| 복구 후 살아남은 행 | 165 | 207 |
| 잃은 데이터 | 42초치 | 없음 |
| 복구 시간 | 7초 | 7초 |
| DB 서버가 침해되면 | 백업 서버 접근 키가 있어 백업까지 위험 | 백업 서버로 접속할 수단이 없음 |

- A는 WAL 파일이 다 차거나 `archive_timeout`(300초)이 지나 닫힐 때만 전송합니다. 닫히기 전의 변경은 DB 서버와 함께 사라지므로 사고 시점에 따라 0~300초를 잃습니다.
- B는 쓰는 중인 WAL까지 실시간으로 받습니다(`.partial`). 복구할 때 그 파일까지 재생합니다.
- 복구 시간은 전송 방식이 아니라 베이스 백업 크기와 재생할 WAL 양이 정합니다.

## 실험 2: DB 서버 전체 삭제 후 복구

행을 넣는 중에 db1 VM을 강제 종료하고 삭제한 뒤, 새 VM에서 처음부터 복구했습니다.

| 구간 | 걸린 시간 | 한 일 |
| --- | --- | --- |
| 새 서버 준비 | 15분 15초 | VM 생성, Ubuntu 설치, 고정 IP, SSH 키 (수동) |
| 서버 구성 | 1분 32초 | `site.yml --limit db` |
| 데이터 복구 | 13초 | `restore.yml -e wal_source=stream` |
| 합계 | 17분 0초 | 삭제 직전 마지막 행까지 복구, 손실 없음 |

전체의 약 90%가 OS 설치 구간입니다. 자동화한 구간은 합쳐서 1분 45초입니다.

## 실험 3: 앱을 붙인 상태에서 DB 서버 삭제 후 복구

실험 2는 숫자만 넣는 연습용 테이블이었습니다. 이번에는 app1에서 도는 DrimFlow 앱이 db1을 쓰는 상태에서 같은 사고를 냈습니다. DrimFlow는 업무 흐름의 진행 위치를 DB에 기록하고, 재시작하면 멈춘 곳부터 이어 가는 워크플로 엔진입니다.

1. 150만 원 주문을 넣어 흐름이 "팀장 승인 대기"에서 멈추게 함 (상태 `WAITING`, 재고 40)
2. db1 VM을 삭제. 앱은 떠 있지만 요청에 응답하지 못함
3. 새 VM에서 `site.yml --limit db`, `restore.yml -e wal_source=stream`으로 복구
4. 앱 재시작 후 승인 신호 전송

| 구간 | 걸린 시간 | 한 일 |
| --- | --- | --- |
| 새 서버 준비 | 11분 50초 | VM 생성, Ubuntu 설치, 고정 IP, SSH 키 (수동) |
| 서버 구성 | 1분 36초 | `site.yml --limit db` (앱 전용 계정과 접속 규칙 포함) |
| 데이터 복구 | 15초 | `restore.yml -e wal_source=stream` (복구 자체 7초) |
| 앱 재시작, 승인, 확인 | 2분 4초 | `systemctl restart drimflow`, 승인 신호, 결과 조회 |
| 합계 | 15분 45초 | DB 복귀까지는 13분 41초 |

| 확인한 것 | 결과 |
| --- | --- |
| 복구 직후, 앱을 켜기 전 | 같은 실행 번호가 `WAITING`, 재고 40 (사고 직전 상태 그대로) |
| 승인 신호 | `202`, 실행 상태 `DONE`, 결과 `APPROVED` |
| 지나간 노드 | 9개. 승인 대기 앞의 4개는 사고 전, 뒤의 5개는 복구 후. 재고 차감 노드는 한 번 |
| 재고 | 40 → 39 (정확히 1 감소) |
| 같은 승인 재전송 | `409` "실행이 이미 끝났습니다" |

- 베이스 백업과 WAL은 PostgreSQL 서버 전체를 담으므로, 앱용 DB를 나중에 추가해도 백업 쪽은 바꿀 것이 없었습니다.
- 앱 전용 계정과 접속 규칙이 `site.yml`에 들어 있어, 새 서버에서 플레이북 한 번으로 앱이 다시 붙을 수 있는 상태가 됐습니다.
- 앱의 "정확히 한 번"은 진행 위치와 업무 데이터(재고)가 같은 DB에 있고, 그 DB가 사고 직전 시점까지 손실 없이 복구됐기 때문에 성립합니다. 방식 A처럼 마지막 구간을 잃는 백업이었다면 잃은 구간의 주문은 다시 넣어야 합니다.

## 측정 기준 (실험 3부터 공통)

- 시작: db1 VM을 강제 종료한 시각
- 끝 1 (서비스 재개): 앱 재시작 뒤 승인 신호가 처리되고 재고 차감 1회와 재전송 409를 확인한 시각
- 끝 2 (정상화): WAL 수신이 다시 돌고 새 베이스 백업이 끝난 시각
- 조건: 승인 대기 주문 1건, 데이터 몇 MB, WAL 출처는 방식 B
- 기준선 (태그 drill-1-manual): 끝 1까지 15분 45초 (새 서버 준비 11분 50초, 서버 구성 1분 36초, 데이터 복구 15초, 앱 재시작 · 승인 · 확인 2분 4초). 끝 2는 재지 않음

## 운영 중 발견 1: VM 시계가 멈춰 예약 백업이 빠짐

훈련 이틀 뒤 상태를 점검하다 발견했습니다. 세 서비스가 모두 `active`였는데도 새벽 3시 베이스 백업이 돌지 않았습니다.

| 단계 | 내용 |
| --- | --- |
| 증상 | VM 3대의 시계가 실제보다 약 26시간 늦음. VM 기준으로는 아직 전날이라 03:00 타이머가 실행되지 않음 |
| 원인 | Mac이 잠들면 VM이 통째로 멈추고 시계도 멈춤. chrony 기본값 `makestep 1 3`은 시작 직후 3번까지만 시계를 한 번에 맞추고, 그 뒤의 큰 차이는 조금씩만 따라감 |
| 수정 | `site.yml`에서 `makestep 1 -1`로 변경 (1초 넘게 어긋나면 언제든 한 번에 맞춤) |
| 검증 | Mac을 재워 349초 차이를 다시 만들자, 깨어난 지 약 6분 20초 뒤 3대 모두 스스로 349초를 한 번에 옮김 (chrony 로그로 확인) |

- 시계를 맞추자 밀린 베이스 백업이 바로 실행됐습니다(타이머의 `Persistent=true`). WAL 수신은 계속 정상이어서 데이터 손실 위험은 없었지만, 복구 때 재생할 WAL이 하루치 더 늘어난 상태였습니다.
- 서비스가 `active`인지와 백업이 실제로 만들어지는지는 별개였습니다. 감시를 만들 때 "마지막 베이스 백업이 만들어진 지 몇 시간인지"와 "시계 동기화 여부"를 넣을 근거입니다.
- 운영 서버라면 시계를 한 번에 옮기는 설정을 조심해야 합니다. 이 실습은 호스트가 잠들면 VM이 멈추는 환경이고 차이가 항상 뒤처지는 방향이라 한 번에 맞추는 쪽을 골랐습니다.
- 검증 값은 chrony를 재시작한 지 16분 뒤(확인 간격 64초)에 잰 것입니다. 깨어난 뒤에도 6분가량은 시계가 틀려 있고, 오래 켜 둔 상태에서는 확인 간격이 길어져 더 걸릴 수 있습니다.

## 한계와 개선 방향

- 새 서버 준비가 수동입니다. 미리 만든 VM 이미지나 자동 설치(cloud-init)로 줄이는 것이 가장 효과가 큰 개선입니다.
- 백업을 암호화하지 않았습니다. 백업 서버가 침해되면 방식과 무관하게 데이터가 유출됩니다.
- 비밀번호를 Git에 올리지 않는 파일로만 관리합니다. Ansible Vault로 바꿀 수 있습니다.
- 백업 서버가 한 대입니다. 다른 위치에 한 벌 더 두는 구성이 필요합니다.
- 백업 실패를 알리는 감시가 없습니다.
- 데이터가 몇 MB 수준입니다. 복구 시간은 데이터 크기에 따라 늘어납니다.
- 복구 뒤 정상화 절차가 수동 명령 몇 줄입니다. 플레이북으로 옮길 수 있습니다.
- 대기 서버를 두는 이중화(스트리밍 복제)는 다루지 않았습니다.
- 실험 3은 승인 대기 실행 1건으로 확인했습니다. 실행이 진행 중(RUNNING)인 순간의 사고와 DB 밖 부수효과(외부 시스템 호출)는 다루지 않았습니다.
- 앱 서버는 한 대이고 앞단(리버스 프록시, TLS)이 없습니다. 앱 실행 파일 빌드도 수동입니다.
