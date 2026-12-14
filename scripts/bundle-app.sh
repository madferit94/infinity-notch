#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build.sh
bin="$(scripts/build.sh --show-bin-path)"
app="$PWD/build/InfinityNotch.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp "$bin/InfinityNotch" "$bin/inotch" "$app/Contents/MacOS/"
mkdir -p "$app/Contents/Resources/GraphView"
cp Sources/InfinityNotchApp/GraphView/{BrainGraph.html,*.webp} "$app/Contents/Resources/GraphView/"
rm -f "$app/Contents/Resources/BrainGraph.html"
mkdir -p "$app/Contents/Resources/Sounds"
cp Sources/Sounds/{stone,snap}.wav "$app/Contents/Resources/Sounds/"
stems=(connection knowledge verification time intent execution)
assets=(assets/graphics/gauntlet/pose-{receive,hold,release,rest}.png assets/graphics/brain/second-brain@2x.png)
for stem in "${stems[@]}"; do assets+=("assets/graphics/stones/$stem.png" "assets/graphics/stones/$stem-micro.png"); done
for asset in "${assets[@]}"; do
    destination="$app/Contents/Resources/${asset##*/}"
    if [[ -f "$asset" ]]; then
        cp "$asset" "$destination"
    elif [[ -f "$destination" ]]; then
        rm "$destination"
    fi
done
mkdir -p "$app/Contents/Resources/GauntletArt"
cp Sources/GauntletArt/InfinityNotch.icns "$app/Contents/Resources/"
cp Sources/GauntletArt/{rest,receive,closing,hold,flick,release}-{empty,set}.png Sources/GauntletArt/{sockets,gesture}.json "$app/Contents/Resources/GauntletArt/"
cp Sources/GauntletArt/{rig.bin,rig.json,studio.hdr,brushed-normal.png,brushed-rough.png} "$app/Contents/Resources/GauntletArt/"
cp Sources/GauntletArt/crystal-{space,mind,reality,time,soul,power}.png "$app/Contents/Resources/GauntletArt/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleName</key><string>Infinity Notch</string>
<key>CFBundleIdentifier</key><string>local.infinitynotch.app</string>
<key>CFBundleIconFile</key><string>InfinityNotch.icns</string>
<key>CFBundleExecutable</key><string>InfinityNotch</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>INotchDevelopmentBundle</key><true/>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app/Contents/MacOS/inotch"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
echo "$app"

