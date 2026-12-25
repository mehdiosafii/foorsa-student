# Foorsa Voice: what it is made of

Foorsa Voice takes other people's voices out of a person's calls and voice notes, on their own computer. It uses
these works, unchanged:

- **VoxLock** by Arbaz Siddiqui, the network that keeps one voice (`enroll.onnx`, `chunk_int8.onnx`).
  <https://huggingface.co/arbazsiddiqui/voxlock>, Apache License 2.0
  (<https://www.apache.org/licenses/LICENSE-2.0>). `foorsa-voice.cc` streams it the way its own `core.py` does.
- **WeSpeaker ResNet34-LM** by the WeSpeaker authors, the voice check (`speaker.onnx`), trained on **VoxCeleb** (Nagrani,
  Chung, Xie and Zisserman, University of Oxford). <https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM>,
  Creative Commons Attribution 4.0 (<https://creativecommons.org/licenses/by/4.0/>).
- **ONNX Runtime 1.23.2** by Microsoft, which runs both. <https://github.com/microsoft/onnxruntime>, MIT License. Its own
  third-party notices are in that release.

The test clip `test/two-voices.wav` (not part of the app) is from **LibriSpeech** (Panayotov, Chen, Povey and Khudanpur),
Creative Commons Attribution 4.0, <https://www.openslr.org/12>: readers 4077 and 1995, made louder or softer and put together.
