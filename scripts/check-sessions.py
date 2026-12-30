"""Exercise the multi-session UI with concurrent local development examples (MOCK)."""
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import time
import unicodedata


def main():
    build = Path(__file__).resolve().parents[1] / "build"
    root = Path(tempfile.mkdtemp(prefix="sessions-", dir=build))
    support, brain = root / "Support", root / "Brain"
    import os
    app = Path(os.environ.get("INOTCH_APP", build / "InfinityNotch.app"))
    env = {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(brain)}
    examples = [
        ("Notch", "codex", "MOCK-storage", "SQLite 저장 방식을 검토합니다.", "PreToolUse"),
        ("Notch", "claude", "MOCK-tests", "스냅 실패 후 복구를 검증합니다.", "PermissionRequest"),
        ("Notch", "antigravity", "MOCK-policy", "프로젝트 수집 범위를 점검합니다.", "Stop"),
        ("Notch", "hermes", "MOCK-handoff", "다음 작업을 인계합니다.", "post_llm_call"),
        ("Portfolio", "claude", "MOCK-report", "경기별 패스 지표를 비교합니다.", "PreToolUse"),
        ("Portfolio", "codex", "MOCK-review", "패스 성공률의 분모는 전체 시도로 고정하기로 했습니다. 이유는 경기별로 같은 기준을 쓰기 위해서입니다.", "Stop"),
    ]
    for project in {"Notch", "Portfolio"}:
        (support/project).mkdir(parents=True)

    def send(agent, data):
        subprocess.run([app/"Contents/MacOS/inotch", "ingest-mock", "--agent", agent],
                       input=json.dumps(data), text=True, env=env, check=True)

    def deliver(row):
        project, agent, sid, prompt, last = row
        cwd = str(support/project)
        if agent == "antigravity":
            common = {"conversationId":sid, "cwd":cwd, "workspacePaths":[cwd]}
            send(agent, common | {"hookEventName":"PreInvocation","invocationNum":0,
                                  "lastUserInput":prompt+"\n[결정 scope] 허용한 프로젝트만 수집한다 이유: 프로젝트 간 기록 분리"})
            send(agent, common | {"hookEventName":last,"fullyIdle":True})
        elif agent == "hermes":
            common = {"session_id":sid,"cwd":cwd}
            send(agent, common | {"hook_event_name":"pre_llm_call","extra":{"user_message":prompt}})
            send(agent, common | {"hook_event_name":last,"extra":{"assistant_response":
                 "[할일 handoff] 다음 세션에서 인계 문서를 확인한다"}})
        else:
            common = {"session_id":sid,"cwd":cwd}
            if sid in {"MOCK-storage","MOCK-tests","MOCK-report"}:
                prompt += "\n[결정 storage] 로컬 저장소는 SQLite로 한다 이유: 오프라인 복구"
            send(agent, common | {"hook_event_name":"UserPromptSubmit","prompt":prompt})
            send(agent, common | {"hook_event_name":last,"tool_name":"Read"})

    cmd = ["/usr/bin/open", "-n", "-g", "-W", "--stdout", root/"app.log", "--stderr", root/"errors.log",
           "--env", "INOTCH_SUPPORT="+str(support), "--env", "INOTCH_BRAIN="+str(brain), app, "--args", "--check-sessions"]
    print(root, flush=True)
    with subprocess.Popen(cmd) as process:
        for _ in range(240):
            if (support/"policy.json").exists():
                break
            assert process.poll() is None, "app exited before accepting development examples"
            time.sleep(0.05)
        else:
            raise TimeoutError("project policy")
        send("codex", {"session_id":"MOCK-private-rejected", "cwd":str(root/"private-rejected"),
                       "hook_event_name":"UserPromptSubmit", "prompt":"MOCK-private-text"})
        snapshot = {"id":"MOCK-paseo", "cwd":str(support/"Notch"), "provider":"claude",
                    "persistence":{"provider":"claude","sessionId":"MOCK-tests"}}
        send("paseo", {"type":"fetch_agent_response","payload":{"agent":snapshot}})
        send("paseo", {"type":"agent_update","payload":{"kind":"upsert","agent":snapshot}})
        with ThreadPoolExecutor(max_workers=len(examples)) as pool:
            list(pool.map(deliver, examples))
        assert process.wait(timeout=35) == 0
    assert "attentionNavigation=true" in (root/"app.log").read_text()
    assert "multiSessionProjectSnap=true" in (root/"app.log").read_text()
    assert "receptionSettings=true" in (root/"app.log").read_text()
    doctor = subprocess.check_output([app/"Contents/MacOS/inotch", "doctor"], env=env, text=True)
    (root/"doctor.txt").write_text(doctor)
    projects, drops = doctor.split("전체 거절 사유")
    first, second = unicodedata.normalize("NFC", projects).split(unicodedata.normalize("NFC", str(support/"Portfolio")))
    for project_report, names in [(first, ["Codex","Claude Code","Antigravity","Hermes","Paseo"]),
                                  (second, ["Codex","Claude Code"])]:
        lines = [line.strip().split(" · ")[0] for line in project_report.splitlines() if "개발용 예시(MOCK)" in line]
        assert sorted(lines) == sorted(names)
    assert "Codex · 개발용 예시(MOCK) · 프로젝트 미허용 1건" in drops
    assert "private" not in drops and "private" not in (support/"drops.log").read_text()
    with sqlite3.connect((brain/"memory.db").as_uri()+"?mode=ro", uri=True) as db:
        assert list(db.execute("SELECT origin,count(*) FROM events GROUP BY origin")) == [("dev_mock",12)]
        assert db.execute("SELECT session_key,paseo_id FROM paseo_links").fetchall() == [("claude:MOCK-tests","MOCK-paseo")]
        assert db.execute("SELECT count(*) FROM sessions").fetchone() == (6,)
        snaps = list(db.execute("SELECT snap_id,gen_dir,status FROM snapshots"))
        assert len(snaps) == 1 and snaps[0][2] == "verified"
        sessions = {row[0] for row in db.execute("SELECT session_key FROM snapshot_ranges WHERE snap_id=?", (snaps[0][0],))}
        assert sessions == {agent+":"+sid for project,agent,sid,_,_ in examples if project=="Notch"}
        decisions = list(db.execute("SELECT status,sources_json FROM decision_versions WHERE topic_key='storage'"))
        assert len(decisions) == 1 and decisions[0][0] == "current"
        sources = json.loads(decisions[0][1])
        assert len(set(sources)) == 2
        authors = db.execute("SELECT session_key FROM events WHERE delivery_id IN (?,?)", sources).fetchall()
        assert set(authors) == {("codex:MOCK-storage",), ("claude:MOCK-tests",)}
    handoff = (brain/"snapshots"/snaps[0][1]/"handoff.md").read_text()
    assert all((prompt in handoff) == (project == "Notch") for project,_,_,prompt,_ in examples)
    assert handoff.count("로컬 저장소는 SQLite로 한다") == 1
    assert all(source in handoff for source in sources)
    assert len(list((brain/"handoffs").glob("*/latest.md"))) == 1
    assert all((root/name).stat().st_size > 1000 for name in ["sessions-rail.png","session-projects.png","reception-settings.png"])
    print("개발용 예시(MOCK) · 세션 6개 · 2개 프로젝트 · 한 스냅에 공급자 4종 4세션 · Paseo 반복 입력 2회 → 연결 1개 · 나머지 2개 원본 대기 · 같은 결정 1건에 출처 2개")


if __name__ == "__main__":
    main()
