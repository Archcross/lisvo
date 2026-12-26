# Lisvo（聽字）

Mac 原生的語音轉文字 App：分講者、輸出時間軸。辨識、分講者與潤飾都在本機處理。
iPhone 收件會用 iCloud 雲碟同步音檔與逐字稿。Mac 上直接開啟音檔或使用即時字幕時，逐字稿會存到指定的輸出資料夾。若這個資料夾有開雲端同步，逐字稿也會同步。

- 產品介紹：<https://archcross.com/tools/lisvo/>（English: <https://archcross.com/en/tools/lisvo/>）
- 下載：[GitHub Releases](https://github.com/Archcross/lisvo/releases/latest)，免費。第一次打開的步驟見下方「安裝」。

Free, open-source speech-to-text app for Mac. Transcribes recordings with speaker labels and timestamps,
and shows live captions with translation, all on your Mac.

## 功能

- **兩種辨識模式**
  - 快速：Mac 內建語音辨識（Speech 框架的 SpeechTranscriber）。要指定語言。系統缺少這個語言的模型時，Lisvo 會要求 macOS 下載並安裝。
  - 精準：Whisper large-v3-turbo（WhisperKit，Core ML 版）。第一次使用會下載模型，可以自動偵測語言。
- **兩種模式對講者的方式不同**
  - 快速：先轉整個檔案，再用每個片語的時間對到講者，一句話中途換人會切開。文字最早出現。
  - 精準：開啟分講者時先找出每位講者說話的時段，再把每位講者連續說話的那段聲音分別交給 Whisper。WhisperKit 對中文的逐字時間不可靠，
    用字詞時間對講者會錯，所以改成這樣；代價是少了跨講者的前後文，偶爾會有錯字。
- **分講者**：FluidAudio 的離線 VBx 流程（pyannote 分段＋WeSpeaker 聲紋），跑在 Neural Engine。可自動判斷人數、指定人數或關閉。分講者失敗時會提示，轉錄照常繼續，結果不標講者。
- **講者改名**：轉錄完成後，「講者」列列出每位講者，點一下就能改名。按「儲存」後會更新原資料夾的檔案，並顯示已儲存的檔案數。你自己改過或移走的檔案會略過。寫入失敗時可以直接重試。兩位講者改成同一個名字就會合併。
- **認出講者**（選用）：改名時勾「記住這個人的聲音」，之後轉錄會比對聲紋。
  - 夠像就直接標名字；不夠確定只提示「可能是某某？」由你確認；不像就維持「講者 1」。說話不到 10 秒的講者不記也不比對。
  - 只有讀取聲紋（比對、查看或刪除名單）時才要 Touch ID，沒有指紋可用時改用這台 Mac 的登入密碼。逐字稿先存好才比對，取消也不影響。
    iPhone 傳來的檔案不會主動跳驗證，要認人時按「辨認講者」。
  - 人名與聲紋逐筆加密，只存在這台 Mac。金鑰由安全晶片（Secure Enclave）產生，拿不出晶片，檔案複製到別台電腦也解不開；
    重置或更換 Mac 後要重新記。聲紋不寫進逐字稿，也不放 iCloud。聲紋能辨認個人，記住別人的聲音前請先取得對方同意。
  - 門檻用 20 份錄音量過（各取前 20 分鐘）：同一份錄音裡，同一人前後半段的相似度都在 0.90 以上，不同人最高約 0.64；
    跨錄音互比時，0.64～0.80 之間幾乎沒有落點。比對時，同名聲紋取最高分。第一名至少 0.75，且比第二個名字高至少 0.10，才直接標名。最高分達 0.67 但未達直接標名條件時只提示。跨錄音的結果沒有逐一人工核對，
    換麥克風、多人搶話時仍可能認錯，請看一眼再用。
- **中文字形修正**（中文（台灣），自動）：Mac 內建辨識常把「只是」「上面」「回到」「系統」「注意」轉成「隻是」「上麵」「迴到」「係統」「註意」，「帳號」寫成「賬號」，
  精準模式的簡轉繁也會把「了解」「干擾」轉成「瞭解」「乾擾」。Lisvo 用字庫判斷哪個寫法能和前後字組成常用的詞，換成那個；
  組不成詞的不動（「一隻貓」「吃麵」照舊）。不用 AI，快速、精準模式與即時字幕都會做，不必開 Apple Intelligence。
- **AI 潤飾**（選用）：潤飾版另存，原文與時間軸不變。
  - 選「中文（台灣）」且字庫載入成功時，修同音錯字（「成機」→「成績」、「認針」→「認真」）。程式用字庫依讀音列出讀音相同或相近的整句，
    Mac 內建模型（Foundation Models）只回答哪一句最通順，正反兩種順序各問一次；兩次都選字庫排第一的那句才改。
    改法偏保守：只換字庫裡常用的詞，字庫沒收的行業用語與三字以下的短句不動，所以有些錯字會留著。
    標點很少的段落請模型只補標點，程式只把模型加的標點插回原文，原文的字一個都不改；
    模型順手改了字的地方，前後都不插標點。模型大量刪字、加字或拒答時，那段保留原文。
    口頭禪用規則處理：刪掉單獨成句或前後都是標點的「嗯」「呃」（接在問句後面的保留），同一個字連續三次以上收成一個（笑聲、疊字詞例外）。
    模型不改寫句子，所以不會把口語改成書面語，也不會補字或刪字。
  - 其他語言、選「自動偵測」或字庫載入失敗時，Mac 內建模型直接潤飾整段，可能改動措辭。要用字庫修正台灣華語，請明確選「中文（台灣）」。
- **點句播放**：點逐字稿任何一句，只播那一句的原始音檔，播到句尾自動停；那句會標底色。空白鍵暫停／繼續，播完再按會重播同一句。右鍵可拷貝該句。
- **邊轉邊看**：辨識出來的句子即時顯示。精準模式一開始就帶講者；快速模式的講者等分講者完成後補上。
- **即時字幕**：即時轉成字幕顯示在浮動視窗。「來源」選聽哪裡的聲音：
  - 電腦聲音：Mac 正在播放的聲音（網頁、線上會議、任何 App；不含 Lisvo 自己的播放）。第一次使用要允許「螢幕與系統錄音」。
  - 麥克風：現場演講、面對面談話。用「系統設定 → 聲音 → 輸入」選的麥克風，中途接上或拔掉耳機會自動改接新裝置。第一次使用要允許「麥克風」。

  只用快速模式（Mac 內建辨識，暫定文字約 0.1 秒更新），不分講者、不潤飾；停止時存成逐字稿到本機輸出資料夾，名稱用內容摘要（見下方「輸出」）。
  浮動視窗的字幕從底部往上滾：新字出現在最後一行，舊的從上緣捲出去，不會用「…」省略。
  在主視窗上方工具列切到「字幕」：「聽」選說話的語言（和檔案轉錄的語言分開設定），按「開始字幕」或 ⇧⌘L。
- **即時翻譯**（選用）：「譯成」選繁體中文、英文、日文或韓文，用 Mac 內建翻譯（Translation 框架）在本機翻，
  浮動視窗上面一行淡色原文、下面兩行黃色譯文。遇到逗號、冒號或句號的那一段就先翻；Apple 即時辨識常常一長串不加標點，
  所以沒標點的部分超過 12 個中日文字（英韓文 8 個字）時也先暫時翻，最快每秒更新一次，之後遇到標點再換成正式譯文。
  每句定案後再按整句重翻一次，存檔的譯文用整句的版本，前後文完整、比較準。
  第一次用某組語言時主視窗會跳出系統的語言包下載提示，下載完自動開始翻，期間已定案的句子會補翻。
  停止時另存「名稱_翻譯.txt」（每句前面是開始時間）。和「聽」相同的語言不會出現在「譯成」選單。
- **中英互譯**（「聽」選中文（台灣）時，「譯成」多一個「中英互譯」）：給中英夾雜的講者用。中文的段落翻成英文、英文的段落翻成繁體中文，
  每段看有沒有兩個以上的漢字決定方向。
  - 同時跑中文和英文兩個辨識器。中文辨識器會把整句英文聽成亂碼（「I thinke shoudanist bcauseh…」），
    所以中文結果裡沒有中文字的段落，換成英文辨識器同一段、信心夠高的句子；中文句子裡夾的英文單字（「這個 project 的 deadline」）維持中文辨識器的結果。
  - 整句英文講完約 1～2 秒後才換成正確的英文（要等英文辨識器那句定案），之前字幕上先是中文辨識器的版本。
  - 每段定案最多多等 1.5 秒，等英文辨識器跟上再合併，所以主視窗的定案句子比只聽中文晚一點出現；浮動字幕不受影響。
- **不遺失稿子**
  - 即時字幕在本機記下定案句子，暫定文字每隔至少 2 秒才寫一次。當機或被強制結束後，下次打開 Lisvo 會嘗試把可讀的草稿存成逐字稿，最後尚未寫入的文字可能遺失。正常存檔後會刪除草稿。
  - 檔案轉完先用原錄音檔名存一份原稿，再潤飾與命名，完成後換成正式的資料夾。潤飾途中按「停止」，會保留原稿。
  - 字幕或轉錄還在進行時結束 App（包含關掉主視窗），會先詢問；字幕可以選「存檔並結束」。
- **iPhone 收件**：iPhone 分享到 iCloud 雲碟「Lisvo/收件」的音檔，Lisvo 收到就自動轉錄，逐字稿存回 iCloud。

## 從 iPhone 傳音檔

不需要付費開發者帳號，用 iCloud 雲碟當收件匣：

```
iCloud 雲碟/Lisvo/
├── 收件/     iPhone 存進來的音檔
├── 已處理/   轉完的音檔移到這裡，不會重複轉錄
└── 逐字稿/   轉好的逐字稿，iPhone「檔案」App 直接看得到
```

- Lisvo 開著時每 3 秒看一次「收件」。檔案同步完整（大小連續兩次相同）才開始轉，用當下的模式、語言、講者與潤飾設定。
- 正在轉錄或正在播放時不會打斷，排隊等候；Lisvo 沒開時進來的檔案，下次打開會補轉。
- 轉失敗或按了停止的檔案留在「收件」，這次開著期間不再自動重試，下次打開 App 再試。
- 只有收件匣的逐字稿會自動存到「iCloud 雲碟/Lisvo/逐字稿」。Mac 上拖進來的檔案沿用設定的輸出資料夾。
- 選單「檔案 > 打開 iCloud 收件資料夾」可以直接打開。

### iPhone 捷徑設定（只需一次）

iOS 版本不同，選項名稱可能略有差異。

1. 打開「捷徑」App，點右上「＋」建立新捷徑，名稱改成「傳到 Lisvo」。
2. 加入動作「儲存檔案」，輸入選「捷徑輸入」。
3. 展開「儲存檔案」，關閉「詢問儲存位置」，資料夾選「iCloud 雲碟 > Lisvo > 收件」。
4. 打開捷徑的詳細資訊（ⓘ），開啟「在分享表單中顯示」。
5. 使用時：在「語音備忘錄」點一則錄音，按分享，選「傳到 Lisvo」。

如果分享選單裡找不到這個捷徑，也可以直接選「儲存到檔案」，存到同一個「收件」資料夾。

## 輸出

逐字稿預設存到「文件/逐字稿」，在「聽字 > 設定」（⌘,）可以改，改完之後都沿用。完成後按右側的資料夾按鈕，可打開這份逐字稿所在的資料夾。按「清除」可重新開始，已存的檔案不會刪除。

每次轉錄在輸出資料夾下建立一個子資料夾「日期 時間-主旨」，例如「2026-12-23 1405-新產品上市時程與分工討論」，
時間是開始轉錄的時間。日期在前，Finder 依名稱排序就是依時間排序。裡面的檔案用同一個名稱開頭，單獨搬走也看得出是哪一場。

主旨用內容摘要：轉好後交給 Mac 內建的 Foundation Models，把逐字稿概括成一句 10～15 字的中文（其他語言 3～8 個英文字），
錄音檔名看不出內容時比較好找。逐字稿太長時平均抽樣約 1,500 字送給模型。
Apple Intelligence 沒開、語言不支援或模型沒給出合用的標題時，沿用原錄音檔名（即時字幕則用「即時字幕」），主視窗會提示原因。
原錄音檔名一律記在 JSON 的 `sourceFileName`。下表的「檔名」指「日期 時間-主旨」。

| 檔案 | 內容 |
|---|---|
| `檔名.txt` | 依講者分段的純文字 |
| `檔名_時間軸.txt` | 每句一行：`[00:01:23] 講者 1：……` |
| `檔名_maxqda.txt` | 與 aTrain 相同的 MAXQDA 匯入格式 |
| `檔名.srt`、`檔名.vtt` | 字幕檔，含講者 |
| `檔名.json` | 每句的文字、起訖時間與講者資料。快速模式另保留辨識器提供的片語時間，精準模式未啟用逐字時間 |
| `檔名_潤飾.txt` | AI 潤飾產生結果時才有。模型無法使用時會提示並略過 |

純文字看不出語氣，AI 解讀時容易把玩笑或客套當真。除 SRT 外，匯出檔都附上這段說明：

> 這是語音轉出的逐字稿，沒有保留語氣、表情和現場情況，也可能有錯字。
> 請不要只憑文字推斷說話者的態度或情緒。
> 遇到可能是玩笑、反話、客套或猶豫的句子，請就該時間軸聆聽原音檔確認。

文字檔（含即時字幕的 `檔名_翻譯.txt`）放在最前面，VTT 放在註解，JSON 放在 `notice` 欄位。SRT 沒有註解語法，加了會變成字幕，所以不附。

## 系統需求

- Apple 晶片的 Mac，macOS 26 以上
- AI 潤飾需要開啟 Apple Intelligence

## 安裝

有兩種方式，裝好的 App 一樣。

### 方式一：在終端機貼一行指令

打開「終端機」，貼上這一行再按 Return。更新到新版也是同一行：

```bash
curl -fsSL https://raw.githubusercontent.com/Archcross/lisvo/main/scripts/install.sh | zsh
```

腳本從 GitHub 下載最新版，核對檔案指紋（SHA-256）和簽章後裝進「應用程式」，不用管理員密碼，也不改系統設定。
下載與驗證完成後才會替換 App。若替換失敗，腳本會嘗試把舊版移回原位。現有版本相同或更新且簽章檢查通過時，腳本會略過安裝。
更新時 Lisvo 開著會自動關閉，進行中的字幕或轉錄由 Lisvo 先詢問；0.1.2 及更早版本或讀不到版本號時，腳本會先在終端機確認。
Lisvo 沒有經過 Apple 公證，用這種方式安裝時 macOS 不會要求「強制打開」，等於由你自己決定信任它；
執行前可以先看 [腳本內容](scripts/install.sh)。

### 方式二：下載 zip

到 [Releases](https://github.com/Archcross/lisvo/releases) 下載 `Lisvo-版本.zip`，解壓縮後把 `Lisvo.app` 拖進「應用程式」資料夾。
繁體中文系統上，App 會顯示成「聽字」。

### 用 zip 安裝，第一次打開會被 macOS 擋下

Lisvo 沒有經過 Apple 公證（notarization）。公證要先加入 Apple 付費開發者計畫（每年 99 美元），
這個專案目前沒有付費，所以第一次打開時 macOS 會跳出「無法打開」的警告。許多個人開發的免費、開源 Mac App 也是這樣發佈。
程式碼全部公開在這裡，不放心的話可以自己從原始碼建置（見下方「開發」）。

照下面做一次就好，之後可以直接打開：

1. 在「應用程式」資料夾雙按 Lisvo，出現警告時按「完成」。
2. 選擇「蘋果」選單 >「系統設定」，在側邊欄按「隱私權與安全性」。
3. 往下捲到「安全性」，Lisvo 那一行按「打開」，再按「強制打開」。這個按鈕在嘗試打開後約一小時內才會出現，過了就回到第 1 步重來。
4. 輸入登入密碼，按「好」。

步驟依照 Apple 的說明〈[打開未識別開發者的 Mac App](https://support.apple.com/zh-tw/guide/mac-help/mh40616/mac)〉。

### 其他限制

- 只支援 Apple 晶片的 Mac、macOS 26 以上（見「系統需求」）。
- 0.1.2 以前的版本每次更新，macOS 都會當成新的 App，「螢幕與系統錄音」與「麥克風」權限要重新允許。之後的版本改用固定憑證簽署，
  換過去時要再允許一次。用 zip 更新時，上面的打開步驟可能要再做一次。
- 精準模式第一次使用會下載 Whisper 模型，分講者第一次使用會下載分講者模型，都要連網。
- 第三方套件的授權全文放在 App 裡：在 `Lisvo.app` 按右鍵「顯示套件內容」，位置是 `Contents/Resources/Licenses`。

### 檢查更新

App 內可從主視窗右下角「檢查更新」按鈕或選單列「聽字 > 檢查更新…」手動檢查新版，也能勾選／取消「啟動時自動檢查更新」。預設開啟自動檢查。Lisvo 會向 GitHub Releases API 查詢公開版本資訊，沒有上傳音檔或逐字稿。按「略過此版本」後，自動檢查不再提示這一版，手動檢查仍會顯示。

## 開發

需要 Xcode 26 以上（macOS 26 SDK）。

```bash
# 組成 build/Lisvo.app
scripts/build-app.sh

# 組成發佈用的 build/Lisvo-版本.zip（上傳到 GitHub Releases）
scripts/package-release.sh

# 安裝腳本：想裝到別的資料夾測試，不動「應用程式」裡的那份
test_directory="$(mktemp -d)" && LISVO_INSTALL_DIR="$test_directory" scripts/install.sh

# 改了 Resources/Icon/AppIcon.svg 之後，重新產生 App 圖示（需要 brew install librsvg）
scripts/make-icon.sh

# 命令列測試：和 App 走同一套流程
swift run transcriber-cli 音檔.m4a --mode accurate --lang zhTW --speakers auto --polish

# 模擬即時字幕：照真實速度一段一段送進辨識器，印出暫定與定案文字和延遲（加 --bilingual 同時跑英文辨識器；加 --draft 資料夾 會邊說邊寫草稿，中途強制結束可測試救回）
swift run transcriber-cli 音檔.m4a --live --speed 1

# 對已轉好的逐字稿 JSON 重跑中文校正，印出改了哪些字與花費時間（不改原檔）
swift run transcriber-cli 逐字稿.json --recheck forms      # 字形修正
swift run transcriber-cli 逐字稿.json --recheck polish     # AI 潤飾（同音字挑選、補標點、口頭禪）

# 量聲紋認人的準確度，只印相似度，不存聲紋
swift run transcriber-cli --voices 錄音1.m4a 錄音2.m4a
```

模型存放位置：

- Whisper：`~/Library/Application Support/Lisvo/Models/Whisper`
- 分講者：`~/Library/Application Support/Lisvo/Models/Diarization`
- 記住的聲音（不是模型，已加密）：`~/Library/Application Support/Lisvo/Voices/voices.json`
- 即時字幕草稿（不是模型，存檔後就刪除）：`~/Library/Application Support/Lisvo/Drafts`
- 快速模式與即時翻譯的語言包由系統管理

簽署：鑰匙圈裡有名為「Lisvo Local Signing」的自簽程式碼簽署憑證時用它簽，否則用臨時簽署（ad-hoc）。
臨時簽署每次重新建置，macOS 都當成新的 App，「螢幕與系統錄音」權限要重新允許；用固定憑證就不用。
也可以用環境變數 `LISVO_SIGN_IDENTITY` 指定其他憑證名稱。

## 程式結構

- `Sources/TranscriberCore`：音檔轉換、兩個辨識引擎、分講者、講者對應、聲紋比對與加密、中文校正（字形修正與同音字挑選）、潤飾、匯出、整體流程、即時字幕與即時翻譯、iPhone 收件
- `Sources/TranscriberCore/Resources/Lexicon`：中文字庫（取自知音注音輸入法，見下方「第三方元件」）
- `Sources/TranscriberApp`：SwiftUI 介面
- `Sources/transcriber-cli`：命令列測試工具

## 第三方元件

除了中文字庫，都不放在本專案裡：套件由 Swift Package Manager 建置時下載，模型由 App 第一次使用時下載。

| 元件 | 用途 | 授權 |
|---|---|---|
| [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) | 精準模式的 Whisper 執行環境 | MIT |
| [Whisper large-v3-turbo（Core ML 版）](https://huggingface.co/argmaxinc/whisperkit-coreml) | 精準模式的辨識模型，原始模型為 OpenAI Whisper | MIT |
| [FluidAudio](https://github.com/FluidInference/FluidAudio) | 分講者流程 | Apache 2.0 |
| [speaker-diarization-coreml](https://huggingface.co/FluidInference/speaker-diarization-coreml) | 分講者模型，由 [pyannote/speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) 轉換 | CC BY 4.0 |
| [swift-argument-parser](https://github.com/apple/swift-argument-parser) | WhisperKit 的相依套件 | Apache 2.0 |
| [知音注音輸入法](https://github.com/Archcross/attune)的字庫（隨附於 `Sources/TranscriberCore/Resources/Lexicon`） | 中文字形修正與同音字挑選。詞庫衍生自[小麥注音輸入法](https://github.com/openvanilla/McBopomofo)（MIT）；部分詞頻與前後詞搭配由 [PTT 中文語料](https://github.com/zake7749/Gossiping-Chinese-Corpus)（Apache 2.0）與 [twngrams](https://huggingface.co/datasets/taiwan-corpora/twngrams)（CC0）統計，不含語料原文 | MIT |

分講者方法出自 pyannote 分段（Plaquet & Bredin, 2023）、WeSpeaker 聲紋（Wang et al., 2023）與 VBx 分群（Landini et al., 2022）。

## 授權

[Apache License 2.0](LICENSE)，© 2026 ArchCross。「Lisvo」「聽字」名稱與 App 圖示不隨授權開放當作商標使用，見 [NOTICE](NOTICE)。
