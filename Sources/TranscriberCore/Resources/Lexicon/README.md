# 中文字庫

Lisvo 的中文校正（字形修正、同音字挑選）用的字庫，從[知音注音輸入法（ArchCross Attune）](https://github.com/Archcross/attune)
的 `Source/Data` 原樣複製，沒有重新產生或修改。

| 檔案 | 內容 | 格式 |
|---|---|---|
| `data.txt` | 約 18 萬個詞的注音讀音與詞頻分數 | 每行「讀音 詞 分數」，讀音以 `-` 分隔每個字，分數是 log10 機率 |
| `data-context.txt` | 約 66 萬組「前一個詞後面接這個詞」的機率 | 每行「前詞 後詞 分數」，機率是 10^(-分數/100) |

## 來源與授權

- 知音：MIT License，全文見 `Attune-LICENSE.txt`。
- 知音衍生自 OpenVanilla 的[小麥注音輸入法（McBopomofo）](https://github.com/openvanilla/McBopomofo)，
  詞庫隨原專案以 MIT License 釋出（版權聲明同見 `Attune-LICENSE.txt`）。
- 口語詞頻與部分新增詞彙，以及 `data-context.txt` 的一部分，由
  [PTT 中文語料](https://github.com/zake7749/Gossiping-Chinese-Corpus)（Kai-Chou Yang，Apache License 2.0）斷詞統計而得，
  只收錄詞與次數或機率，不含語料原文。
- `data-context.txt` 另一部分由 [twngrams](https://huggingface.co/datasets/taiwan-corpora/twngrams)（CC0 1.0）統計而得。

更新時，先在知音的 `Source/Data` 執行 `make all` 產生 `data.txt`。`data-context.txt` 已納入知音版本控制，這個指令不會重建它。複製這兩個檔案到本目錄，再比對檔案內容並記下知音的版本。
