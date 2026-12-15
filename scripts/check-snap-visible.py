"""Captures the snap preview from OUTSIDE the app (screencapture -l) and checks that the gauntlet reaches the screen.

In-app captures read the Metal drawable back and cannot see a compositing failure.
Needs Screen Recording permission for the calling terminal. Saves nothing; uses isolated folders under build/.
"""
import subprocess
import tempfile
import time
from pathlib import Path

from PIL import Image


def main():
    project = Path(__file__).resolve().parents[1]
    root = Path(tempfile.mkdtemp(prefix="snap-visible-", dir=project / "build"))
    (root / "shots").mkdir()
    watcher = root / "watch"
    subprocess.run(["swiftc", "-O", project / "scripts/dev/watch-snap-window.swift", "-o", watcher], check=True)
    app = project / "build/InfinityNotch.app"
    with subprocess.Popen(["/usr/bin/open", "-n", "-g", "-W", "--env", f"INOTCH_SUPPORT={root}/Support",
                           "--env", f"INOTCH_BRAIN={root}/Brain", app, "--args", "--check-preview"]) as live:
        pid = None
        for _ in range(100):
            found = subprocess.run(["pgrep", "-f", "MacOS/InfinityNotch --check-preview"],
                                   capture_output=True, text=True).stdout.split()
            if found:
                pid = found[0]
                break
            time.sleep(.05)
        assert pid, "app did not start"
        subprocess.run([watcher, pid, "12"], cwd=root, check=True)
        assert live.wait(timeout=20) == 0
    shots = sorted((root / "shots").glob("*.png"))
    visible = 0
    for shot in shots:
        with Image.open(shot) as image:
            alpha = image.convert("RGBA").getchannel("A")
        # Leave out the bottom label: it was visible even when the gauntlet was not.
        art = alpha.crop((0, 0, alpha.width, int(alpha.height * .9)))
        visible += sum(art.histogram()[128:]) > art.width * art.height * .05
    print(f"{root}: 외부 캡처 {len(shots)}장 중 건틀렛이 보이는 화면 {visible}장")
    # The capture rate depends on the load, and the last shots are the fade-out.
    assert visible >= 5 and visible >= len(shots) * .6


if __name__ == "__main__":
    main()
