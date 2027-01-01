"""Exercise the actual bundle and its terminal helper with fresh, isolated 개발용 예시(MOCK)."""
import hashlib
import json
import os
import plistlib
import shlex
import sqlite3
import subprocess
import sys
import time
from pathlib import Path

from PIL import Image


def main():
    # Needs a screen someone could see: outside captures, synthetic clicks and hit tests do not work on a locked
    # or sleeping display. Say so instead of reporting a failure of the product.
    if subprocess.run([Path(__file__).resolve().parent / "dev/screen-hidden.sh"]).returncode == 0:
        print("화면이 잠겨 있거나 꺼져 있어 이 검사를 돌릴 수 없습니다.", file=sys.stderr)
        raise SystemExit(3)
    repo = Path(__file__).resolve().parents[1]
    app = Path(os.environ.get("INOTCH_APP", repo / "build/InfinityNotch.app"))
    check = subprocess.run([sys.executable, repo / "scripts/check-sessions.py"], check=True,
                           text=True, capture_output=True, timeout=65)
    root = Path(check.stdout.splitlines()[0])
    assert root.resolve().parent == (repo/"build").resolve()
    print(root, flush=True)
    support, brain = root/"Support", root/"Brain"
    env = {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(brain)}
    resources = app/"Contents/Resources"
    icon = plistlib.loads((app/"Contents/Info.plist").read_bytes())["CFBundleIconFile"]
    assert (resources/icon).read_bytes() == (repo/"Sources/GauntletArt"/icon).read_bytes()
    for stone in ["connection","knowledge","verification","time","intent","execution"]:
        for suffix in [".png","-micro.png"]:
            name = stone + suffix
            assert (resources/name).read_bytes() == (repo/"assets/graphics/stones"/name).read_bytes()
    assert (resources/"second-brain@2x.png").read_bytes() == (repo/"assets/graphics/brain/second-brain@2x.png").read_bytes()
    with sqlite3.connect((brain/"memory.db").as_uri()+"?mode=ro", uri=True) as db:
        pid, initial_snap = db.execute("SELECT project_id, snap_id FROM snapshots WHERE status='verified'").fetchone()

    # The time limits on terminal queries catch a hang; they are not a speed test (a busy Mac took over 5 s once).
    def query(action, *args, folder="Notch", project=pid, error=None):
        proc = subprocess.run([app/"Contents/MacOS/inotch", "context", action, "--expect-project", project, *args],
                              cwd=support/folder, env=env, text=True, capture_output=True, timeout=30)
        data = json.loads(proc.stdout)
        if error is None:
            assert proc.returncode == 0, data
        else:
            assert proc.returncode != 0 and data == {"error":error}, data
        return data

    query("questions", error="denied")
    query("status", error="denied")
    def saved_state():
        with sqlite3.connect((brain/"memory.db").as_uri()+"?mode=ro", uri=True) as db:
            ledger = tuple(db.iterdump())
        snapshots = {p.relative_to(brain): hashlib.sha256(p.read_bytes()).hexdigest()
                     for p in (brain/"snapshots").rglob("*") if p.is_file()}
        return ledger, snapshots, (support/"policy.json").read_bytes()

    before = saved_state()
    subprocess.run(["/usr/bin/open", "-g", "-n", "-W", "--stdout", root/"restored-launch.log", "--stderr", root/"restored-launch-errors.log",
                    "--env", "INOTCH_SUPPORT="+str(support), "--env", "INOTCH_BRAIN="+str(brain),
                    app, "--args", "--check-launch"], check=True, timeout=18)
    restored = (root/"restored-launch.log").read_text()
    assert "sessionRail=true" in restored and "checkLaunch=true" in restored, restored
    assert saved_state() == before, "다중 세션 복원 후 원장·스냅·수집 정책 변경"
    subprocess.run(["/usr/bin/open", "-g", "-n", "-W", "--stdout", root/"compact.log", "--stderr", root/"compact-errors.log",
                    "--env", "INOTCH_SUPPORT="+str(support), "--env", "INOTCH_BRAIN="+str(brain),
                    app, "--args", "--check-compact-support"], check=True, timeout=18)
    assert "compactUnsupported=true" in (root/"compact.log").read_text(), (root/"compact-errors.log").read_text()
    assert (root/"compact-unsupported.png").stat().st_size > 0
    assert saved_state() == before, "Compact Snap 지원 안내 조회 후 원장·스냅·수집 정책 변경"
    print("Compact Snap 미지원 안내 선택·닫기와 원장·세대 파일·수집 정책 일치 확인", flush=True)
    # Only the two development sheets in this private fixture request a window capture.
    with subprocess.Popen(["/usr/bin/open", "-n", "-W", "--stdout", root/"home.log", "--stderr", root/"home-errors.log",
                           "--env", "INOTCH_SUPPORT="+str(support), "--env", "INOTCH_BRAIN="+str(brain),
                           app, "--args", "--check-brain-home"]) as live:
        deadline = time.monotonic() + 65
        while live.poll() is None:
            if time.monotonic() > deadline:
                live.terminate()
                raise TimeoutError("세컨드 브레인 화면 검사 시간 초과")
            for stage in ("read", "ack"):
                request = root / ("handoff-" + stage + ".png.request")
                if request.is_file() and not request.is_symlink():
                    number = request.read_text()
                    if number.isdecimal() and int(number) > 0:
                        subprocess.run(["/usr/sbin/screencapture", "-x", "-o", "-l", number,
                                        root / ("sheet-" + stage + ".png")], timeout=5)
                        request.unlink()
            time.sleep(.05)
        assert live.returncode == 0
    assert "brainHome=true" in (root/"home.log").read_text(), (root/"home-errors.log").read_text()
    assert "paseoDispatchGate=true" in (root/"home.log").read_text()
    assert "manualHandoffGate=true" in (root/"home.log").read_text()
    assert "lateReceiptInOpenSheet=true" in (root/"home.log").read_text()
    assert "independentSavePrivacy=true" in (root/"home.log").read_text()
    assert not (support / "hermes-buttons-v1").exists()
    receipts = list((support / "paseo-handoffs-v1").glob("*/*"))
    assert len(receipts) == 1 and (receipts[0] / "read").is_dir() and (receipts[0] / "acknowledged").is_dir()
    assert not (receipts[0] / "created").exists()
    for gate in ["ringStoneButtons=6", "ringMouseClicks=12", "ringFallbackButtons=6", "smallWindowRecords=true", "projectSearch=true", "reviewQuestionSources=true", "reviewCopyButton=true", "homeProjectSnap=true", "otherProjectSavedDuringEdit=true", "savedTodoPower=true", "decisionRunSource=true", "taskHandoffCopy=true", "naturalDecisionSource=true", "liveSourceRevocation=true"]:
        assert gate in (root/"home.log").read_text()
    for name in ["brain-home","brain-detail","brain-terminal","brain-home-small","brain-stone-source","brain-portfolio","brain-independent-save","brain-ring-fallback","brain-search","brain-review","brain-review-copy","brain-linked-run","brain-task-handoff","brain-decision-candidate","brain-revoked-source"]:
        with Image.open(root/(name+".png")) as img:
            assert img.width >= 740 and img.height >= 490
    with sqlite3.connect((brain/"memory.db").as_uri()+"?mode=ro", uri=True) as db:
        assert db.execute("SELECT count(DISTINCT project_id) FROM snapshots WHERE status='verified'").fetchone() == (2,)
    result = query("search", "--text", "sqlite")
    assert len(result["entries"]) == 1 and result["state"] == "verified"
    entry, = result["entries"]
    assert entry["reason"] == "오프라인 복구" and len(entry["citations"]) == 2
    assert {c["agent"] for c in entry["citations"]} == {"Codex", "Claude Code"}
    snap = result["snapshot"]
    review = query("questions")
    assert query("questions", "--at", snap) == review
    query("questions", "--at", "missing-snapshot", error="snapshot_not_found")
    question, = review["questions"]
    assert review["snapshot"] == snap and review["project"] == pid
    assert question["kind"] == "compareSessions" and question["records"] == [entry]
    assert query("status")["snapshot"] == snap and not query("search","--text","없는결정")["entries"]
    command = (root/"question-command.txt").read_text()
    # The app copied the question before the subsequent project snap in the conflict/retry check.
    assert initial_snap != snap
    pinned = query("questions", "--at", initial_snap, "--id", question["id"])
    assert pinned["snapshot"] == initial_snap and pinned["questions"] == [question]
    support_arg, brain_arg, helper, *argv = shlex.split(command)
    assert support_arg.startswith("INOTCH_SUPPORT=") and Path(support_arg.split("=",1)[1]).samefile(support)
    assert brain_arg.startswith("INOTCH_BRAIN=") and Path(brain_arg.split("=",1)[1]).samefile(brain)
    assert Path(helper).samefile(app/"Contents/MacOS/inotch")
    assert argv == ["context", "questions", "--expect-project", pid, "--at", initial_snap, "--id", question["id"]]

    def copied(folder="Notch", error=None):
        result = subprocess.run(["/bin/sh", "-c", command], cwd=support/folder, env=env,
                                capture_output=True, text=True, timeout=30)
        if error is None:
            assert result.returncode == 0 and json.loads(result.stdout) == pinned
        else:
            assert result.returncode != 0 and json.loads(result.stdout) == {"error":error}

    copied()
    copied(folder="Portfolio", error="denied")
    query("questions", "--at", snap, "--id", "unknown", error="question_not_found")
    for c in entry["citations"]:
        ref = query("source", "--at", snap, "--id", c["id"])["entries"][0]["citations"][0]
        assert ref["mock"] and ref["line"] == 1 and ref["storedText"].endswith("오프라인 복구")
        raw = json.loads((brain/ref["path"]).read_text().splitlines()[ref["line"]-1])
        assert raw["payload"]["text"] == ref["storedText"]
    query("search", "--text", "SQLite", folder="Portfolio", error="denied")
    query("status", project="other", error="project_mismatch")
    query("source", "--at", snap, "--id", "unknown", error="source_not_found")
    policy_file = support/"policy.json"
    policy = json.loads(policy_file.read_bytes())
    policy["paused"] = True
    policy_file.write_text(json.dumps(policy))
    assert len(query("search", "--text", "SQLite")["entries"]) == 1
    policy["sessionsDeny"] = ["codex:MOCK-storage"]
    policy_file.write_text(json.dumps(policy))
    assert not query("search", "--text", "SQLite")["entries"]
    assert not query("questions")["questions"]
    assert not query("questions", "--at", snap)["questions"]
    copied(error="question_not_found")
    query("source", "--at", snap, "--id", c["id"], error="source_not_found")
    policy["sessionsDeny"] = []
    scope = next(p for p in policy["projects"] if p.get("terminalReadAllowed"))
    scope["textMode"] = "metadata_only"
    policy_file.write_text(json.dumps(policy))
    assert not query("search", "--text", "SQLite")["entries"]
    assert not query("questions")["questions"]
    assert not query("questions", "--at", snap)["questions"]
    copied(error="question_not_found")
    scope["textMode"] = "scanned"
    policy_file.write_text(json.dumps(policy))
    raw_path = brain/c["path"]
    original = raw_path.read_bytes()
    try:
        raw_path.write_bytes(original + b" ")
        query("search", "--text", "SQLite", error="integrity_error")
        query("questions", error="integrity_error")
        copied(error="integrity_error")
    finally:
        raw_path.write_bytes(original)
    scope["terminalReadAllowed"] = False
    policy_file.write_text(json.dumps(policy))
    copied(error="denied")
    query("source", "--at", snap, "--id", c["id"], error="denied")
    # The second project contains one explicitly linked run and its declaration in another session.
    port = next(p for p in policy["projects"] if Path(p["root"]).name == "Portfolio")
    port["terminalReadAllowed"] = True
    with sqlite3.connect((brain/"memory.db").as_uri()+"?mode=ro", uri=True) as db:
        pid2, = db.execute("SELECT project_id FROM projects WHERE root_path=?", (port["root"],)).fetchone()
    try:
        policy_file.write_text(json.dumps(policy))
        candidate_page = query("search", "--text", "성공률의 분모", folder="Portfolio", project=pid2)
        candidate, = candidate_page["entries"]
        assert candidate["state"] == "pending" and candidate["pendingReason"] == "semantic_inference"
        ref, = candidate["citations"]
        pin = ["--at", candidate_page["snapshot"]]
        qid_candidate = "pendingDecision/" + candidate["id"]
        q, = query("questions", *pin, "--id", qid_candidate, folder="Portfolio", project=pid2)["questions"]
        assert q["records"] == [candidate]
        evidence, = query("source", *pin, "--id", ref["id"], folder="Portfolio", project=pid2)["entries"]
        raw = json.loads((brain/ref["path"]).read_text().splitlines()[ref["line"]-1])
        assert evidence["citations"][0]["storedText"] == raw["payload"]["text"] == candidate["title"] + ". 이유는 " + candidate["reason"] + "."
        document = subprocess.check_output([app/"Contents/MacOS/inotch", "context", "handoff", "--expect-project", pid2, *pin],
                                           cwd=support/"Portfolio", env=env, text=True)
        section = document.split("## 자동 추출한 결정 후보 (검토 대기)\n")[1].split("\n## ")[0]
        assert all(t in section for t in [candidate["title"], candidate["reason"], ref["id"]])
        assert not any(candidate["title"] in line and "**현재**" in line for line in document.splitlines())
        policy["sessionsDeny"] = [ref["sessionKey"]]
        policy_file.write_text(json.dumps(policy))
        assert not query("search", "--text", "성공률의 분모", folder="Portfolio", project=pid2)["entries"]
        query("questions", *pin, "--id", qid_candidate, folder="Portfolio", project=pid2, error="question_not_found")
        query("source", *pin, "--id", ref["id"], folder="Portfolio", project=pid2, error="source_not_found")
        policy["sessionsDeny"] = []
        policy_file.write_text(json.dumps(policy))
        page = query("search", "--text", "복구 검사 유지", folder="Portfolio", project=pid2)
        record, = page["entries"]
        run, = record["linkedRuns"]
        assert run["outcome"] == "tool_failed" and run["exitCode"] == 0 and run["declarations"] == [record["citations"][0]["id"]]
        qid = "citedRunFailed/" + record["id"]
        question, = query("questions", "--at", page["snapshot"], "--id", qid, folder="Portfolio", project=pid2)["questions"]
        assert question["records"] == [record]
        result = query("source", "--at", page["snapshot"], "--id", run["citation"]["id"], folder="Portfolio", project=pid2)
        citation = result["entries"][0]["linkedRuns"][0]["citation"]
        raw = json.loads((brain/citation["path"]).read_text().splitlines()[citation["line"]-1])
        assert raw["deliveryId"] == citation["id"] and raw["payload"]["command"] == "swift test" and citation["mock"]
        policy["sessionsDeny"] = [citation["sessionKey"]]
        policy_file.write_text(json.dumps(policy))
        assert not query("search", "--text", "복구 검사 유지", folder="Portfolio", project=pid2)["entries"]
        query("questions", "--at", page["snapshot"], "--id", qid, folder="Portfolio", project=pid2, error="question_not_found")
    finally:
        policy["sessionsDeny"] = []
        port["terminalReadAllowed"] = False
        policy_file.write_text(json.dumps(policy))
    print("명시한 실행의 결정·선언·도구 결과·원문 줄 및 실행 세션 철회 확인")
    print("번들 아이콘·스톤 원본 일치 / 홈·결정·원문·터미널 / 앱 종료 후 CLI / 범위·철회·변조 차단 통과")


if __name__ == "__main__":
    main()
