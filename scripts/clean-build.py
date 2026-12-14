"""List (default) or delete (--apply) build/ outputs that nothing refers to.

Kept: build caches and bundles (spm, module-cache, cache, config, security, tmp, InfinityNotch.app, local),
anything named as `build/<name>` in docs/, README.md, scripts/ or Sources/ (evidence linked from the worklog),
and anything modified in the last 15 minutes (a check may still be running). build/tests is emptied.
Only top-level entries of this project's build/ are touched.
"""
from pathlib import Path
import re
import shutil
import sys
import time

KEEP = {"spm", "module-cache", "cache", "config", "security", "tmp", "InfinityNotch.app", "local", "tests"}


def size(path):
    if path.is_symlink() or path.is_file():
        return path.lstat().st_size
    return sum(p.lstat().st_size for p in path.rglob("*") if p.is_file() and not p.is_symlink())


def main():
    apply = sys.argv[1:] == ["--apply"]
    if sys.argv[1:] not in ([], ["--apply"]):
        raise SystemExit("usage: clean-build.py [--apply]")
    repo = Path(__file__).resolve().parents[1]
    build = repo / "build"
    refs = set()
    sources = [repo / "README.md", *(repo / "docs").rglob("*.md"), *(repo / "docs").rglob("*.txt"),
               *(repo / "scripts").glob("*"), *(repo / "Sources").rglob("*.swift")]
    for source in sources:
        if source.is_file():
            refs.update(re.findall(r"build/([A-Za-z0-9._@+-]+)", source.read_text(errors="ignore")))
    recent = time.time() - 15 * 60
    targets = [p for p in sorted(build.iterdir())
               if p.name not in KEEP and p.name not in refs and not p.name.startswith(".") and p.lstat().st_mtime < recent]
    tests = [p for p in (build / "tests").iterdir()] if (build / "tests").is_dir() else []
    total = sum(size(p) for p in targets + tests)
    for p in targets:
        print(p.name)
    print(f"{'삭제' if apply else '삭제 후보'} {len(targets)}개 + tests 하위 {len(tests)}개 · {total / 1048576:.0f}MB"
          + ("" if apply else " · 실제로 지우려면 --apply"))
    if apply:
        for p in targets + tests:
            assert p.resolve().is_relative_to(build.resolve()) or p.is_symlink()
            if p.is_dir() and not p.is_symlink():
                shutil.rmtree(p)
            else:
                p.unlink()


if __name__ == "__main__":
    main()
