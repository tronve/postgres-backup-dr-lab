#!/usr/bin/env python3
"""새 DB에는 주문 흐름이 없으므로 흐름 파일을 읽어 앱에 저장하고 배포한다.

사용법: load-flow.py <앱 주소>/wf <흐름 파일>
이미 배포돼 있으면 아무것도 하지 않는다. 흐름 파일은 DrimFlow의 것이라 이 저장소에 올리지 않는다 (.gitignore).
"""
import json
import sys
import urllib.error
import urllib.request

base, path = sys.argv[1], sys.argv[2]


def call(method, url, body=None):
    request = urllib.request.Request(base + url, method=method, data=None if body is None else json.dumps(body).encode(),
                                     headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=10) as response:
            return json.loads(response.read() or "{}")
    except urllib.error.HTTPError as error:
        if method == "GET" and error.code == 404:
            return None
        sys.exit(f"{method} {url} 실패 (HTTP {error.code}): {error.read().decode()}")


try:
    with open(path, encoding="utf-8") as file:
        flow = json.load(file)
except FileNotFoundError:
    sys.exit(f"흐름 파일이 없습니다: aws/{path}")

flow_id = flow["flowId"]
now = call("GET", f"/api/flows/{flow_id}")
if now and now.get("activeVersionNo"):
    print(f"{flow_id}: 이미 버전 {now['activeVersionNo']}이 배포돼 있음")
    sys.exit()
if not now:
    now = call("POST", "/api/flows", {"flowId": flow_id, "name": flow["name"], "executionMode": flow["executionMode"]})
draft = call("PUT", f"/api/flows/{flow_id}/draft", {
    "revisionNo": now["draft"]["revisionNo"], "executionMode": flow["executionMode"], "timeout": flow["timeout"],
    "process": flow["process"], "layout": flow["layout"]})
version = call("POST", f"/api/flows/{flow_id}/versions", {"revisionNo": draft["revisionNo"]})["versionNo"]
call("POST", f"/api/flows/{flow_id}/deploy", {"versionNo": version})
print(f"{flow_id}: 버전 {version} 배포함")
