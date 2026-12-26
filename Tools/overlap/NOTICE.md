# MossFormer2 two-speaker separation

Local research preview. Uses the 16 kHz MossFormer2 SS export from
https://huggingface.co/iazShadow/mossformer2-ss-16k-onnx
under Apache 2.0. See the accompanying Apache license.
Lisvo converts the graph and weights into an NPZ archive for local MLX
inference. The app uses both separated channels only for transcription.
