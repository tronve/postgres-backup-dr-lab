#!/usr/bin/env bash
# 자동 검사가 쓰는 프로그램을 받는다. 받은 파일의 지문이 아래 값과 다르면 멈춘다.
# promtool과 amtool은 감시 서버(Ubuntu 26.04)에 깔리는 것과 같은 버전이다.
# 사용법: ci/install-tools.sh <넣을 폴더> promtool|amtool|gitleaks|kubeconform ...
set -euo pipefail
DEST=$1; shift
GH=https://github.com

# get <주소> <sha256> <압축 안의 파일>
get() {
  local tgz; tgz=$(mktemp)
  curl -fsSL --retry 3 -o "$tgz" "$1"
  echo "$2  $tgz" | sha256sum -c --quiet
  tar -xzf "$tgz" -C "$DEST" --strip-components="$(tr -cd / <<< "$3" | wc -c)" "$3"
  rm "$tgz"
}

mkdir -p "$DEST"
for tool in "$@"; do
  case "$tool" in
    promtool) get "$GH/prometheus/prometheus/releases/download/v2.53.5/prometheus-2.53.5.linux-amd64.tar.gz" \
      456eb31530484d181e860e329fa0c6628e79eb388fac670cdeb4fa5d57c74ed9 prometheus-2.53.5.linux-amd64/promtool ;;
    amtool) get "$GH/prometheus/alertmanager/releases/download/v0.28.1/alertmanager-0.28.1.linux-amd64.tar.gz" \
      5ac7ab5e4b8ee5ce4d8fb0988f9cb275efcc3f181b4b408179fafee121693311 alertmanager-0.28.1.linux-amd64/amtool ;;
    gitleaks) get "$GH/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz" \
      551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb gitleaks ;;
    kubeconform) get "$GH/yannh/kubeconform/releases/download/v0.8.0/kubeconform-linux-amd64.tar.gz" \
      9bc2bffbf71f261128533edaf912153948b7ff238f9a531ae6d34466ec287883 kubeconform ;;
    *) echo "모르는 도구: $tool"; exit 1 ;;
  esac
done
