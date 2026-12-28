#!/usr/bin/env python3
"""drill.sh가 부르는 계산. 표준 입력이나 파일을 읽어 정리만 하고 아무것도 바꾸지 않는다.

  drill-tools.py orders <drill-flow 기록> <사고 시각>   접수가 끊긴 구간과 실패 종류
  drill-tools.py events <사고 시각>                    RDS가 남긴 기록을 사고 뒤 몇 초인지로 바꿈 (표준 입력)
  drill-tools.py state <서버 json> <파드 json> <사고 난 서버>   서버와 앱의 지금 상태 한 줄. 앱이 다른 서버에서 준비됐으면 앞에 +
  drill-tools.py denied <서버의 네트워크 규칙 로그> <시작 시각(밀리초)> <보낸 쪽 주소...>   그 주소에서 나가다 막힌 접속 수
"""
import collections
import datetime
import json
import re
import sys


def orders(path, start):
    with open(path, encoding="utf-8") as log:
        lines = [line.split() for line in log]
    rows = sorted((int(row[1]) / 1e9 - start, int(row[2]) / 1e9 - start, int(row[3])) for row in lines if len(row) == 5)
    accepted = [row for row in rows if row[2] in (200, 202)]
    failed = [row for row in rows if row[1] > 0 and row[2] not in (200, 202)]
    if not failed:
        print("실패한 접수 없음")
        return
    before = max((row[1] for row in accepted if row[1] < failed[0][1]), default=0)
    after = min((row[1] for row in accepted if row[0] > failed[-1][0]), default=None)
    print(f"첫 실패 직전 접수: 사고 {before:.1f}초 뒤")
    if after is None:
        print("그 뒤로 온전히 접수된 때 없음")
    else:
        between = sum(1 for row in accepted if before < row[1] < after)
        print(f"마지막 실패 뒤 첫 접수: 사고 {after:.1f}초 뒤")
        print(f"접수가 온전하지 않던 시간: {after - before:.1f}초 (그사이 실패 {len(failed)}건, 접수 {between}건)")
    codes = collections.Counter("응답 없음" if row[2] == 0 else f"HTTP {row[2]}" for row in failed)
    print("실패한 응답: " + ", ".join(f"{name} {count}건" for name, count in codes.most_common()))


def events(start):
    for line in sys.stdin:
        when, _, message = line.rstrip("\n").partition("\t")
        if message:
            seen = datetime.datetime.fromisoformat(when.replace("Z", "+00:00"))
            print(f"  사고 {seen.timestamp() - start:+.0f}초 ({seen.astimezone():%H:%M:%S}) {message}")


def ready(item):
    return any(c["type"] == "Ready" and c["status"] == "True" for c in item["status"].get("conditions", []))


def phase(pod):
    """준비되지 않은 앱이 어디까지 갔는지: 이미지를 받는 중인지, 켜지는 중인지, 켜졌는데 주문을 못 받는지"""
    app = (pod["status"].get("containerStatuses") or [{}])[0]
    waiting = app.get("state", {}).get("waiting", {}).get("reason")
    word = f"준비 중({waiting})" if waiting else "켜졌지만 주문은 못 받음" if app.get("started") else "켜지는 중"
    return word + (f", 다시 켜짐 {app['restartCount']}번" if app.get("restartCount") else "")


def state(nodes_path, pods_path, broken):
    with open(nodes_path, encoding="utf-8") as file:
        nodes = json.load(file)["items"]
    with open(pods_path, encoding="utf-8") as file:
        pods = json.load(file)["items"]
    zones = {n["metadata"]["name"]: n["metadata"]["labels"].get("topology.kubernetes.io/zone", "?")[-2:] for n in nodes}

    def place(name):
        return zones.get(name, "?") + ("(사고 난 서버)" if name == broken else "") if name else "자리 찾는 중"

    servers = sorted(f"{place(n['metadata']['name'])} {'정상' if ready(n) else '응답 없음'}" for n in nodes)
    apps, moved = [], False
    for pod in sorted(pods, key=lambda p: p["metadata"]["creationTimestamp"]):
        name = pod["spec"].get("nodeName", "")
        if "deletionTimestamp" in pod["metadata"]:
            word = "정리 중"
        elif ready(pod):
            word = "주문 받음"
            moved = moved or (name != broken)
        else:
            word = "응답 없음" if name == broken else phase(pod)
        apps.append(f"{place(name)} {word}")
    print(("+" if moved else "-") + f"서버: {', '.join(servers)} / 앱: {', '.join(apps) or '없음'}")


# 네트워크 규칙 로그는 버전마다 모양이 다르다. 새 버전은 주소와 판정을 msg 한 줄에 글로 적는다
FLOW = re.compile(r"Src IP: (\S+) .* Verdict:? DENY\b")


def denied(path, start, *addresses):
    count = 0
    with open(path, encoding="utf-8", errors="replace") as log:
        for line in log:
            try:
                row = json.loads(line)
                when = datetime.datetime.fromisoformat((row.get("ts") or row["timestamp"]).replace("Z", "+00:00"))
            except (ValueError, KeyError, AttributeError):
                continue
            flow = FLOW.search(str(row.get("msg")))
            source = flow[1] if flow else row.get("Src IP") if row.get("Verdict") == "DENY" else None
            count += when.timestamp() * 1000 >= int(start) and source in addresses
    print(count)


if __name__ == "__main__":
    command, args = sys.argv[1], sys.argv[2:]
    if command == "orders":
        orders(args[0], float(args[1]))
    elif command == "events":
        events(float(args[0]))
    elif command == "state":
        state(*args)
    elif command == "denied":
        denied(*args)
    else:
        sys.exit(__doc__)
