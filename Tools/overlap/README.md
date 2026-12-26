# 重疊語音分離測試版

在隔離的建置環境安裝 numpy 和 onnx。從 [模型頁](https://huggingface.co/iazShadow/mossformer2-ss-16k-onnx) 取得 mossformer2_ss_16k.onnx。從專案根目錄執行下面的指令。轉換器會驗證來源檔案，目的檔案必須尚未存在。

```sh
mkdir -p build
python3 Tools/overlap/convert.py mossformer2_ss_16k.onnx build/MossFormer2.npz
LISVO_PREVIEW=1 LISVO_OVERLAP_MODEL="$PWD/build/MossFormer2.npz" scripts/build-app.sh release
```

只有指定權重的測試版會包含分離模型。命令列測試可以設定 LISVO_OVERLAP_MODEL 指向同一個檔案。權重雜湊須與 separate.py 相符。正式版不打包這份權重。執行時不需 ONNX Runtime。

精確模式開啟分辨講者並勾選「分離重疊語音」時，會先完成短回應重聽，再用分講者模型偵測兩人同時出聲的片段。分離器把人聲分成兩軌，軌道順序與講者身分無關。Qwen 各自辨識全段和裁切後的人聲，部分片段會降低低頻雜音、調整弱音增益再重聽。

- 句尾漏字必須有兩次一致的辨識，且兩軌都能對上原稿前後文。補字沿用前一詞的時間與講者。
- 插話要能確認另一軌與原稿吻合，且能在原有空檔或時間偏長的字找到唯一可用的位置。必要時縮短交界處的字詞時間，保留原字與原講者。插話會獨立成段，標為未知講者。字幕位置是估計值。
- 分離或重聽失敗時保留原稿。兩人同時說話、微弱插話、背景噪音都可能讓辨識器聽錯，尤其要回聽確認否定詞、姓名和承諾。
