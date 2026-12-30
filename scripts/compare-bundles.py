"""Infinity Notch 두 번들을 실행하지 않고 비교한다. 번들 밖의 세션과 설정은 읽지 않는다."""
import argparse
import hashlib
from pathlib import Path
import plistlib
import re
import subprocess


def text_sections(path):
    # 이 프로젝트에서 만드는 단일 arm64 실행 파일만 지원한다. 서명에 따라 달라지는 헤더는 제외한다.
    if subprocess.check_output(["/usr/bin/lipo", "-archs", path], text=True).strip() != "arm64":
        raise ValueError("단일 arm64 실행 파일만 비교할 수 있습니다.")
    layout = subprocess.check_output(["/usr/bin/otool", "-l", path], text=True)
    uuid = re.search(r"^\s*uuid (\S+)$", layout, re.M)
    sections = {}
    with path.open("rb") as binary:
        for section in layout.split("\nSection\n")[1:]:
            fields = dict(re.findall(r"^\s*(sectname|segname|size|offset)\s+(\S+)", section, re.M)[:4])
            if fields.get("segname") != "__TEXT":
                continue
            name, size = fields["sectname"], int(fields["size"], 0)
            binary.seek(int(fields["offset"]))
            data = binary.read(size)
            if len(data) != size or name in sections:
                raise ValueError("실행 영역을 정확히 구분할 수 없습니다.")
            sections[name] = hashlib.sha256(data).digest()
    if uuid is None or "__text" not in sections:
        raise ValueError("실행 파일 식별자 또는 코드 영역이 없습니다.")
    return uuid[1], sections


def inspect(app):
    contents = app.resolve(strict=True) / "Contents"
    if app.suffix != ".app" or any(path.is_symlink() for path in [contents, *contents.rglob("*")]):
        raise ValueError("심볼릭 링크가 없는 Infinity Notch 번들을 지정하세요.")
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    if info["CFBundleIdentifier"] not in {"local.infinitynotch.app", "local.infinitynotch.app.personal"}:
        raise ValueError("Infinity Notch 번들만 지원합니다.")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
    kind = "개발" if info.get("INotchDevelopmentBundle") is True else "개인"
    print(f'{kind} 번들 {info["CFBundleShortVersionString"]} ({info["CFBundleVersion"]}) · 서명 검증 통과')
    resources = contents / "Resources"
    assets = {p.relative_to(resources): hashlib.sha256(p.read_bytes()).digest()
              for p in resources.rglob("*") if p.is_file()}
    if not assets:
        raise ValueError("비교할 리소스가 없습니다.")
    return {name: text_sections(contents / "MacOS" / name) for name in ("InfinityNotch", "inotch")}, assets


def compare(label, a, b):
    names = a.keys() | b.keys()
    matches = sum(a.get(name) == b.get(name) for name in names)
    print(f"{label} 일치 {matches}/{len(names)}")
    return a == b


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    first, assets = inspect(args.reference)
    other, next_assets = inspect(args.candidate)
    same = True
    for name, (uuid, sections) in first.items():
        next_uuid, next_sections = other[name]
        same &= compare(name + " 실행 영역", sections, next_sections)
        print("빌드 식별자", "일치" if uuid == next_uuid else "다름")
        same &= uuid == next_uuid
    same &= compare("리소스", assets, next_assets)
    print("비교한 범위 일치" if same else "차이가 있는 번들", "· Git 커밋 동일 여부는 별도 확인")
    return 0 if same else 1


if __name__ == "__main__":
    raise SystemExit(main())
