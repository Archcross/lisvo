#!/bin/zsh
# 編譯並組成 build/Lisvo.app，只能在這台 Mac 上執行。
#
# 簽署：鑰匙圈裡有名為「Lisvo Local Signing」的自簽程式碼簽署憑證時用它簽，否則用臨時簽署（ad-hoc）。
# 臨時簽署每次重新建置，macOS 都會當成新的 App，「螢幕與系統錄音」等權限要重新允許；
# 用固定憑證簽署，權限會跟著憑證走，重新建置不用再允許。也可以用 LISVO_SIGN_IDENTITY 指定其他憑證名稱。
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

CONFIG="${1:-release}"
"$ROOT/scripts/build-qwen.sh"
swift build -c "$CONFIG" --product TranscriberApp
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="$ROOT/build/Lisvo.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/TranscriberApp" "$APP/Contents/MacOS/Transcriber"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
[[ -f "$ROOT/Resources/AppIcon.icns" ]] && cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"
# 各語言的 App 名稱（例如繁體中文顯示「聽字」）。
for lproj in "$ROOT/Resources"/*.lproj(N); do
  cp -R "$lproj" "$APP/Contents/Resources/"
done

if [[ "${LISVO_PREVIEW:-0}" == 1 ]]; then
  plutil -replace CFBundleIdentifier -string com.archcross.transcriber.preview15 "$APP/Contents/Info.plist"
  plutil -replace CFBundleName -string "Lisvo Preview 0.2.14" "$APP/Contents/Info.plist"
  plutil -replace CFBundleDisplayName -string "Lisvo Preview 0.2.14" "$APP/Contents/Info.plist"
  sed -i '' 's/"聽字"/"聽字測試版 0.2.14"/g' "$APP/Contents/Resources/zh-Hant.lproj/InfoPlist.strings"
fi
# 授權檔放進 Resources/Licenses：App 裡編進了第三方套件的程式碼，散布 App 時要附上它們的授權全文。
# 套件原始碼在 SwiftPM 的 .build/checkouts；少了任何一份就停下來，不打包缺授權檔的 App。
CHECKOUTS="$ROOT/.build/checkouts"
LICENSES="$APP/Contents/Resources/Licenses"
mkdir -p "$LICENSES"
if [[ "${LISVO_PREVIEW:-0}" == 1 && -n "${LISVO_OVERLAP_MODEL:-}" ]]; then
  cp "$LISVO_OVERLAP_MODEL" "$APP/Contents/Resources/MossFormer2.npz"
  cp "$ROOT/Tools/overlap/NOTICE.md" "$LICENSES/MossFormer2-NOTICE.md"
  cp "$ROOT/LICENSE" "$LICENSES/MossFormer2-LICENSE"
fi
for pair in \
  "$ROOT/LICENSE:Lisvo-LICENSE" \
  "$ROOT/NOTICE:Lisvo-NOTICE" \
  "$CHECKOUTS/FluidAudio/LICENSE:FluidAudio-LICENSE" \
  "$ROOT/Sources/TranscriberCore/Resources/Lexicon/Attune-LICENSE.txt:Attune-LICENSE" \
  "$ROOT/Sources/TranscriberCore/Resources/Lexicon/README.md:Attune-Lexicon-README.md"; do
  cp "${pair%%:*}" "$LICENSES/${pair##*:}"
done
# 辨識器和 Python 執行環境一併安裝，模型仍由使用者在首次轉錄時取得。
cp -R "$ROOT/build/helper/LisvoQwen" "$APP/Contents/Resources/"
QWEN_LICENSES="$LICENSES/LisvoQwen"
"$ROOT/build/mlx-env/bin/python" Tools/licenses.py "$QWEN_LICENSES"
for pair in python@3.14:LICENSE openssl@3:LICENSE.txt xz:COPYING mpdecimal:COPYRIGHT.txt zstd:LICENSE; do
  dep="${pair%%:*}"
  cp "$(brew --prefix "$dep")/${pair##*:}" "$QWEN_LICENSES/$dep.txt"
done
# FluidAudio 內含的其他套件授權（含子資料夾），整個資料夾照原樣複製。
cp -R "$CHECKOUTS/FluidAudio/ThirdPartyLicenses" "$LICENSES/FluidAudio-ThirdParty"

# SwiftPM 套件的資源包（例如 FluidAudio 的音素表）放進 Resources。
for bundle in "$BIN_DIR"/*.bundle(N); do
  cp -R "$bundle" "$APP/Contents/Resources/"
done

# 動態框架放進 Frameworks，並讓執行檔找得到。
for framework in "$BIN_DIR"/*.framework(N); do
  mkdir -p "$APP/Contents/Frameworks"
  cp -R "$framework" "$APP/Contents/Frameworks/"
done
if [[ -d "$APP/Contents/Frameworks" ]]; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/Transcriber" 2>/dev/null || true
fi

# 去掉除錯資訊：裡面有這台 Mac 的完整建置路徑（含使用者名稱），不該跟著 App 發布。要在簽署前做。
strip -S "$APP/Contents/MacOS/Transcriber"

IDENTITY="${LISVO_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  # 先存成變數再比對：pipefail 下接 grep -q 可能讓 security 收到 SIGPIPE，整條判斷變成失敗。
  KNOWN_IDENTITIES="$(security find-identity -p codesigning 2>/dev/null || true)"
  if [[ "$KNOWN_IDENTITIES" == *'"Lisvo Local Signing"'* ]]; then
    IDENTITY="Lisvo Local Signing"
  fi
fi
codesign --force --deep --sign "${IDENTITY:--}" "$APP"
echo "簽署：${IDENTITY:-臨時簽署（ad-hoc）}"
codesign --verify --deep --strict "$APP"
echo "$APP"
