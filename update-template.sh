#!/usr/bin/env bash
# 견본 VM(db1-template)을 최신 상태로 만든다: 복구 때 필요한 패키지를 미리 넣고 밀린 업데이트를 적용한다.
# 견본은 db1과 주소가 같아 함께 켤 수 없다. 그래서 db1을 정상 종료하고, 견본을 켜서 고치고, 끈 뒤 db1을 다시 켠다.
# 그동안(보통 몇 분) 서비스가 끊기고 알림이 온다. 중간에 실패해도 견본을 끄고 db1을 다시 켠 뒤 끝난다.
#
# 언제: template.yml에 패키지가 늘었을 때, patch.yml로 서버를 업데이트한 뒤
# 사용법: ./update-template.sh
set -euo pipefail
cd "$(dirname "$0")"

UTMCTL=${UTMCTL:-/Applications/UTM.app/Contents/MacOS/utmctl}
TEMPLATE=db1-template
VM=db1
DB_IP=$(awk '$1=="db1"{sub(/.*ansible_host=/,""); print $1}' inventory.ini)
SSH_USER=$(sed -n 's/^ansible_user=//p' inventory.ini)
SSH_KEY=$(sed -n 's/^ansible_ssh_private_key_file=//p' inventory.ini)

# 같은 주소의 서버가 도중에 바뀌므로, Ansible이 열어 둔 SSH 연결을 다시 쓰지 않게 한다
export ANSIBLE_SSH_ARGS="-o ControlMaster=no -o ControlPath=none"

state() { "$UTMCTL" status "$1" 2>/dev/null || true; }
wait_stopped() { # VM 이름, 최대 초
  local i
  for ((i = 0; i < $2; i += 2)); do
    case "$(state "$1")" in *stopped*) return 0 ;; esac
    sleep 2
  done
  return 1
}
start_vm() {
  local i
  for ((i = 0; i < 30; i++)); do
    if "$UTMCTL" start "$1"; then return 0; fi
    sleep 1
  done
  return 1
}

VMS=$("$UTMCTL" list)
grep -q " $TEMPLATE\$" <<< "$VMS" || { echo "견본 VM $TEMPLATE 이 없습니다"; exit 1; }
grep -q " $VM\$" <<< "$VMS" || { echo "$VM VM이 없습니다. 먼저 recover.sh로 복구하세요"; exit 1; }
case "$(state "$TEMPLATE")" in *stopped*) ;; *) echo "$TEMPLATE 이 이미 켜져 있습니다. 끈 뒤 다시 실행하세요"; exit 1 ;; esac

# 무슨 일이 있어도 마지막에는 견본이 꺼지고 db1이 켜져 있게 한다
back_to_normal() {
  local rc=$?
  trap - EXIT
  set +e
  if ! wait_stopped "$TEMPLATE" 2; then
    echo "== 견본 끄기"
    "$UTMCTL" stop "$TEMPLATE" --request
    wait_stopped "$TEMPLATE" 60 || { "$UTMCTL" stop "$TEMPLATE" --kill; wait_stopped "$TEMPLATE" 30; }
  fi
  echo "== $VM 다시 켜기"
  case "$(state "$VM")" in *stopped*) start_vm "$VM" ;; esac
  if ! { ansible db -m ansible.builtin.wait_for_connection -a "timeout=120" &&
         ansible db -b -m command -a "{{ pg_bin }}/pg_isready -t 60"; }; then
    echo "$VM 이 정상으로 돌아왔는지 확인하세요"
    exit 1
  fi
  if [ "$rc" -eq 0 ]; then echo "견본 업데이트 끝. 서비스는 1분 안에 다시 붙습니다"; else echo "견본 업데이트 실패 ($VM 은 다시 켜져 있음)"; fi
  exit "$rc"
}

echo "== $VM 정상 종료 (여기서부터 서비스가 끊김)"
trap back_to_normal EXIT
ansible db -b -m command -a "shutdown -h now" > /dev/null 2>&1 || true
wait_stopped "$VM" 180 || { echo "$VM 이 3분 안에 꺼지지 않았습니다"; exit 1; }

echo "== 견본 켜기"
start_vm "$TEMPLATE"
ANSIBLE_HOST_KEY_CHECKING=False ansible all -i "$DB_IP," -u "$SSH_USER" --private-key "$SSH_KEY" \
  -m ansible.builtin.wait_for_connection -a "timeout=120"

echo "== 견본 업데이트 (template.yml, 끝나면 15초 뒤 스스로 꺼짐)"
ANSIBLE_HOST_KEY_CHECKING=False ansible-playbook template.yml -i "$DB_IP," -u "$SSH_USER" --private-key "$SSH_KEY"
echo "== 견본이 꺼지기를 기다림"
wait_stopped "$TEMPLATE" 150 || { echo "견본이 꺼지지 않았습니다"; exit 1; }
