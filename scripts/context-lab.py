"""Prepare a fresh, local-only Mac test project. Does not launch or register any model."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import shlex
import subprocess
import sys
import tempfile
import time


def dev_app(repo):
    build = repo / "build"
    app = build / "InfinityNotch.app"
    info = app / "Contents/Info.plist"
    helper = app / "Contents/MacOS/inotch"
    binary = app / "Contents/MacOS/InfinityNotch"
    if any(p.resolve() != p or not p.is_file() for p in (info, helper, binary)):
        raise ValueError("개발 번들과 build 경로를 확인하세요. 먼저 scripts/bundle-app.sh를 실행하세요.")
    props = plistlib.loads(info.read_bytes())
    if props.get("INotchDevelopmentBundle") is not True or props.get("CFBundleExecutable") != "InfinityNotch":
        raise ValueError("개발 번들만 사용할 수 있습니다.")
    return app, helper


def new_project(build):
    if build.is_symlink() or not build.is_dir():
        raise ValueError("일반 build 폴더가 필요합니다.")
    root = Path(tempfile.mkdtemp(prefix="context-lab-", dir=build))
    for name in ("Support", "Brain", "Trash", "Project"):
        (root / name).mkdir(mode=0o700)
    return root, {"INOTCH_SUPPORT": str(root / "Support"), "INOTCH_BRAIN": str(root / "Brain"),
                  "INOTCH_TRASH": str(root / "Trash")}


def ready(root, helper):
    support = root / "Support"
    return ((root / "Brain/memory.db").is_file() and (support / "context-v1.fifo").is_fifo()
            and (support / "bin/inotch").resolve() == helper)


def prepare(repo, run=subprocess.run, started=ready):
    app, helper = dev_app(repo)
    # Only fresh, private directories. Ignore settings for other checkouts and installed copies.
    base = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(Path.home())}
    run(["/usr/bin/codesign", "--verify", "--strict", "--deep", str(app)], check=True, env=base, timeout=30)
    root, scoped = new_project(repo / "build")
    print("테스트 전용 폴더", root, file=sys.stderr, flush=True)
    project = root / "Project"
    run(["/usr/bin/git", "init", "--quiet", "--template=", str(project)], cwd=root, env=base, check=True, timeout=10)
    launch = ["/usr/bin/open", "-n", "-g"]
    for name, value in scoped.items():
        launch.extend(["--env", name + "=" + value])
    run([*launch, str(app)], env=base, check=True, timeout=15)
    for _ in range(150):
        if started(root, helper):
            break
        time.sleep(0.1)
    else:
        raise ValueError("테스트 앱의 전용 수신기가 준비되지 않았습니다. 기존 설치본에는 연결하지 않았습니다.")

    def cli(*args):
        return run([str(helper), *args], cwd=project, env={**base, **scoped}, check=True, timeout=15,
                   stdout=subprocess.PIPE, text=True, encoding="utf-8").stdout

    # The only project touched is the directory created by this call. Never reuse a previous lab.
    if project.is_symlink() or (project / ".claude").exists() or (project / ".claude").is_symlink():
        raise ValueError("새 프로젝트에 예상하지 않은 설정이 있습니다. 연결을 중단합니다.")
    cli("connect", str(project), "--text", "--agents", "claude", "--yes")
    line = json.loads(cli("meter", "setup"))["statusLine"]
    stable = str(root / "Support/bin/inotch")
    if line.get("type") != "command" or shlex.split(line["command"]) != [
            "/usr/bin/env", "INOTCH_SUPPORT=" + scoped["INOTCH_SUPPORT"], stable, "meter", "claude"]:
        raise ValueError("상태 줄의 대상이 테스트 수신기와 다릅니다.")
    variables = {**scoped, "INOTCH_BIN": stable, "PROJECT": str(project), "INOTCH_REPO": str(repo)}
    script = root / "enter.sh"
    with script.open("x", encoding="utf-8", newline="\n") as stream:
        for key, value in variables.items():
            print("export " + key + "=" + shlex.quote(value), file=stream)
        print('cd -- "$PROJECT"', file=stream)
    return script


def main():
    parser = argparse.ArgumentParser(description="새 테스트 폴더에만 Claude 훅을 연결합니다. 텍스트 저장을 사용합니다.")
    parser.add_argument("--start", action="store_true", help="개발 번들을 열고 이 테스트 폴더만 준비")
    args = parser.parse_args()
    if not args.start:
        parser.print_help()
        return
    if sys.platform != "darwin":
        parser.error("macOS 개발 번들이 필요합니다.")
    os.umask(0o077)
    script = prepare(Path(__file__).resolve().parents[1])
    print("새 터미널에서 아래 줄을 실행하세요. 테스트 요청과 답변이 전용 Brain에 저장됩니다.", file=sys.stderr)
    print("source " + shlex.quote(str(script)))
    print('"$INOTCH_BIN" doctor')
    print('settings="$("$INOTCH_BIN" meter setup)" && claude --settings "$settings"')


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError, subprocess.SubprocessError, plistlib.InvalidFileException) as error:
        sys.exit("테스트 환경 준비 실패 · " + str(error))
