#!/bin/zsh
# 安裝或更新 Lisvo（聽字）：下載 GitHub Releases 的最新版，裝進「應用程式」資料夾。
#
#   curl -fsSL https://raw.githubusercontent.com/Archcross/lisvo/main/scripts/install.sh | zsh
#
# Lisvo 沒有經過 Apple 公證。用瀏覽器下載時，macOS 會要求到系統設定按「強制打開」；用這個腳本安裝則不會。
# 腳本會核對 GitHub 公布的檔案指紋（SHA-256）與 App 的簽章，不用管理員密碼，也不改系統設定。
# 想裝到別的資料夾：在最後的 zsh 前面加上 LISVO_INSTALL_DIR=資料夾。

# 全部包在函式裡，最後一行才執行：下載到一半斷線時，不會只跑前半段。
main() {
  emulate -L zsh
  setopt err_return no_unset pipe_fail

  local repo="Archcross/lisvo"
  local bundle_id="com.archcross.transcriber"
  local folder="${LISVO_INSTALL_DIR:-/Applications}"
  local app="$folder/Lisvo.app"
  # 清理時要用，所以不是區域變數。
  typeset -g work="" stage="" target="$app"
  trap cleanup EXIT
  trap 'exit 130' INT TERM HUP

  [[ "$(uname -s)" == Darwin ]] || fail "Lisvo 只能裝在 Mac 上。"
  # 不看 uname -m：終端機用 Rosetta 執行時，Apple 晶片也會回報 x86_64。
  [[ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" == 1 ]] || fail "Lisvo 只支援 Apple 晶片的 Mac。"
  [[ -d "$folder" ]] || fail "找不到資料夾：$folder"
  [[ -w "$folder" ]] || fail "這個帳號不能寫入 $folder。請用管理員帳號執行，或用 LISVO_INSTALL_DIR 指定別的資料夾。"
  autoload -Uz is-at-least

  work="$(mktemp -d)"
  print "查詢最新版…"
  curl -fsSL --proto '=https' --retry 2 --max-time 30 -o "$work/release.json" \
    "https://api.github.com/repos/$repo/releases/latest" || fail "連不上 GitHub，請稍後再試。"

  local index=0 name="" url="" digest=""
  while name="$(json "assets.$index.name")"; do
    if [[ "$name" == Lisvo-*.zip ]]; then
      url="$(json "assets.$index.browser_download_url")" || url=""
      digest="$(json "assets.$index.digest")" || digest=""
      break
    fi
    (( index += 1 ))
  done
  [[ "$url" == "https://github.com/$repo/releases/download/"* ]] || fail "最新版裡找不到安裝檔。"
  [[ "$digest" =~ '^sha256:[0-9a-f]{64}$' ]] || fail "GitHub 沒有提供檔案指紋，為了安全先不安裝。"

  # 已經是同一版或更新就不換，免得把自己建置的新版換回舊版。App 壞掉時照樣重裝。
  local latest="${${name#Lisvo-}%.zip}" current=""
  [[ ! -e "$app" ]] || current="$(plist "$app" CFBundleShortVersionString)"
  if [[ -n "$current" ]] && is-at-least "$latest" "$current" && codesign --verify --deep --strict "$app" 2>/dev/null; then
    print "已經是最新版（目前 $current，GitHub 上是 $latest），不用更新。"
    return 0
  fi

  print "下載 $name…"
  curl -fL --proto '=https' --retry 2 --progress-bar -o "$work/Lisvo.zip" "$url" || fail "下載失敗，請再試一次。"
  [[ "sha256:$(shasum -a 256 "$work/Lisvo.zip" | cut -d ' ' -f 1)" == "$digest" ]] \
    || fail "檔案指紋不符，下載的檔案可能損壞或被換過，沒有安裝。"

  # 解壓縮到目的資料夾裡的暫存區：同一個磁碟，最後換上新版只是改名，不會複製到一半。
  stage="$(mktemp -d "$folder/.lisvo-install.XXXXXX")"
  ditto -x -k "$work/Lisvo.zip" "$stage" || fail "解壓縮失敗，沒有安裝。"
  local new="$stage/Lisvo.app"
  [[ "$(plist "$new" CFBundleIdentifier)" == "$bundle_id" ]] || fail "安裝檔的內容不是 Lisvo，沒有安裝。"
  codesign --verify --deep --strict "$new" 2>/dev/null || fail "App 的簽章不完整，沒有安裝。"

  local needs="$(plist "$new" LSMinimumSystemVersion)" system="$(sw_vers -productVersion)"
  is-at-least "$needs" "$system" || fail "這一版需要 macOS $needs 以上，這台是 $system。"

  # 新版都檢查好了才關，前面任何一步失敗都不會打斷使用中的 Lisvo。
  quit_running "$app" "$current"
  if [[ -e "$app" ]]; then mv "$app" "$stage/old.app"; fi
  mv "$new" "$app" || fail "無法放進 $folder，已保留原本的版本。"

  print "已安裝 Lisvo $(plist "$app" CFBundleShortVersionString)：$app"
  open "$app" || print "請到 $folder 打開 Lisvo。"
}

fail() {
  print -u2 "安裝沒有完成：$1"
  exit 1
}

# 直接問哪個程式開著這個檔案。比對 ps 的文字不可靠：路徑有中文時會被改寫。
running_pids() { /usr/sbin/lsof -t -- "$1/Contents/MacOS/Transcriber" 2>/dev/null || true; }

# 請 Lisvo 正常結束，跟按 ⌘Q 一樣，絕不強制關閉。
quit_running() {
  local pids="$(running_pids "$1")" pid="" answer=""
  [[ -n "$pids" ]] || return 0

  # 0.1.2 以前的版本被要求結束時不會先問，進行中的字幕或轉錄會直接消失，所以由這裡問。
  if [[ -z "$2" ]] || is-at-least "$2" 0.1.2; then
    { : > /dev/tty } 2>/dev/null || fail "Lisvo 正在執行。請先結束 Lisvo，再執行一次。"
    print -n "Lisvo 正在執行。關閉會中斷進行中的字幕或轉錄，要關閉並更新嗎？[y/N] " > /dev/tty
    read -r answer < /dev/tty || answer=""
    [[ "$answer" == [yY]* ]] || fail "你選擇不關閉 Lisvo，沒有更新。"
  fi

  print "正在關閉 Lisvo…（如果 Lisvo 跳出詢問，請在那裡選擇）"
  for pid in ${(f)pids}; do
    osascript -l JavaScript -e "ObjC.import('AppKit'); const app = $.NSRunningApplication.runningApplicationWithProcessIdentifier($pid); if (!app.isNil()) app.terminate" \
      < /dev/null > /dev/null 2>&1 || true
  done
  local -i deadline=$(( SECONDS + 90 ))
  while [[ -n "$(running_pids "$1")" ]]; do
    (( SECONDS < deadline )) || fail "Lisvo 還開著，沒有更新。請結束 Lisvo 後再執行一次。"
    sleep 0.5
  done
}

json() { plutil -extract "$1" raw -o - "$work/release.json" 2>/dev/null; }

plist() { plutil -extract "$2" raw -o - "$1/Contents/Info.plist" 2>/dev/null || true; }

cleanup() {
  # 舊版已移開、新版還沒放好就中斷時，把舊版放回去。
  if [[ -n "$stage" && -e "$stage/old.app" && ! -e "$target" ]]; then
    mv "$stage/old.app" "$target" || { print -u2 "原本的 Lisvo 在 $stage/old.app"; stage=""; }
  fi
  [[ -z "$stage" ]] || rm -rf "$stage"
  [[ -z "$work" ]] || rm -rf "$work"
}

main "$@"
