"""Erase projects' records through the app's settings path. Development examples (MOCK) in isolated folders.

The gathered files go to a folder of this run (INOTCH_TRASH), never to the person's Trash.
"""
import json
import os
import sqlite3
import subprocess
import tempfile
import time
import unicodedata
from pathlib import Path


def nfc(text):
    return unicodedata.normalize("NFC", str(text))


def main():
    build = Path(__file__).resolve().parents[1] / "build"
    root = Path(tempfile.mkdtemp(prefix="erase-", dir=build))
    support, brain, trash = root / "Support", root / "Brain", root / "Trash"
    app = Path(os.environ.get("INOTCH_APP", build / "InfinityNotch.app"))
    inotch = app / "Contents/MacOS/inotch"
    env = {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(brain), "INOTCH_TRASH": str(trash)}
    for name in ["Kept", "Gone"]:
        (support / name).mkdir(parents=True)
    launch = ["/usr/bin/open", "-n", "-g", "-W"] + [part for key, value in env.items() for part in ("--env", key + "=" + value)]
    print(root, flush=True)

    def send(agent, session, folder, prompt):
        data = {"session_id": session, "cwd": str(support / folder), "hook_event_name": "UserPromptSubmit", "prompt": prompt}
        subprocess.run([inotch, "ingest-mock", "--agent", agent], input=json.dumps(data), text=True, env=env, check=True)

    with subprocess.Popen(launch + ["--stdout", root / "app.log", "--stderr", root / "errors.log",
                                    app, "--args", "--check-erase"]) as process:
        for _ in range(400):
            if (support / "policy.json").exists() and "Gone" in (support / "policy.json").read_text():
                break
            assert process.poll() is None, "app exited before the projects were allowed"
            time.sleep(0.05)
        else:
            raise TimeoutError("project policy")
        send("codex", "MOCK-kept", "Kept", "남길 프로젝트의 요청\n[결정 keep] 연결은 그대로 둔다 이유: 개발용 예시")
        send("claude", "MOCK-gone", "Gone", "연결을 끊을 프로젝트의 요청\n[결정 gone] 기록을 지운다 이유: 개발용 예시")
        code = process.wait(timeout=120)
    log = (root / "app.log").read_text()
    assert code == 0 and "discardPendingText=true" in log and "eraseFlow=true" in log, log + (root / "errors.log").read_text()

    with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
        for table in ["projects", "sessions", "events", "event_stones", "snapshots", "snapshot_ranges",
                      "decision_versions", "knowledge_items", "item_sources", "semantic_batches", "paseo_links"]:
            assert db.execute("SELECT count(*) FROM " + table).fetchone() == (0,), table
        erasures = db.execute("SELECT state, snapshots, staging, paths_json FROM erasures").fetchall()
        assert erasures == [("done", 1, None, None)] * 2, erasures
        published = db.execute("SELECT path, state FROM publications ORDER BY path").fetchall()
        assert published == [("wiki/index.md", "done"), ("wiki/log.md", "done")], published
    gathered = sorted(trash.iterdir())
    assert len(gathered) == 2 and all(nfc(folder.name).startswith("InfinityNotch-지운기록-") for folder in gathered), gathered
    assert sorted(nfc(folder.name).split("-")[2] for folder in gathered) == ["gone", "kept"]
    for folder in gathered:
        slug = nfc(folder.name).split("-")[2]
        # The gathered page is the one that was in the brain: it holds that project's decision and not the other's.
        page = (folder / "wiki/projects" / (slug + ".md")).read_text()
        mine, other = ("연결은 그대로 둔다", "기록을 지운다") if slug == "kept" else ("기록을 지운다", "연결은 그대로 둔다")
        assert mine in page and other not in page, page
        assert (folder / "wiki/projects" / (slug + ".notes.md")).exists()
        assert (folder / "handoffs" / slug / "latest.md").exists()
        assert len(list((folder / "snapshots").iterdir())) == 1
        assert len(list((folder / "raw").rglob("*.jsonl"))) == 1
    # Nothing of either project is left in the brain.
    left = [path.relative_to(brain).as_posix() for path in brain.rglob("*")
            if path.is_file() and not path.name.startswith("memory.db") and path.name != ".writer.lock"]
    assert sorted(left) == ["ontology/rules.yaml", "ontology/schema.yaml", "wiki/index.md", "wiki/log.md"], left
    index, journal = (brain / "wiki/index.md").read_text(), (brain / "wiki/log.md").read_text()
    for name in ["kept", "gone", "Kept", "Gone"]:
        assert name not in index and name not in journal, name
    assert journal.count("erase | 프로젝트 1개의 기록을 지움 | 스냅 1개 · 기록 1건") == 1, journal
    # 본문을 버려도 수신 시각과 종류를 담은 행은 남는다.
    assert journal.count("erase | 프로젝트 1개의 기록을 지움 | 스냅 1개 · 기록 2건") == 1, journal
    assert index.endswith("## 프로젝트\n저장한 프로젝트가 없습니다.\n"), index
    policy = json.loads((support / "policy.json").read_text())
    assert [nfc(project["root"]) for project in policy["projects"]] == [nfc(support / "Kept")], policy
    assert (root / "erase-settings.png").stat().st_size > 1000

    # Files an erase could not hand over wait inside the brain: the doctor says so, and the next start offers
    # them to the Trash again.
    stuck = brain / ".inotch/erased/InfinityNotch-MOCK-left/wiki/projects"
    stuck.mkdir(parents=True)
    (stuck / "mock.md").write_text("개발용 예시(MOCK)")
    doctor = subprocess.check_output([inotch, "doctor"], env=env, text=True)
    assert "지운 기록 1개를 휴지통으로 옮기지 못해 Brain 안에 남아 있습니다" in doctor, doctor
    with subprocess.Popen(launch + ["--stdout", root / "serve.log", "--stderr", root / "serve-errors.log",
                                    app, "--args", "--check-serve"]) as served:
        moved = trash / "InfinityNotch-MOCK-left/wiki/projects/mock.md"
        for _ in range(400):
            if moved.exists():
                break
            assert served.poll() is None, "app exited before recovery"
            time.sleep(0.05)
        else:
            raise TimeoutError("kept folder was not offered to the Trash again")
        assert not (brain / ".inotch/erased").exists()
        (root / "stop").write_text("")
        assert served.wait(timeout=20) == 0
    assert "지운 기록" not in subprocess.check_output([inotch, "doctor"], env=env, text=True)
    print("개발용 예시(MOCK) · 목록에 없는 폴더와 목록에 있는 프로젝트의 기록을 설정 경로로 지움 · 거절하면 그대로 · "
          "파일은 격리 폴더로 · 남은 폴더는 다음 시작 때 다시 휴지통으로")


if __name__ == "__main__":
    main()
