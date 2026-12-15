# Third-party software, models and images

Fonem is free to use. It builds on the open-source work listed below, and
this file carries the notices their licenses ask for. Everything runs on
your Mac.

## Bundled with the app

### whisper.cpp
- What: the speech recognition engine (`whisper.framework`).
- From: https://github.com/ggml-org/whisper.cpp, release `b5907`, file
  `whisper-b5907-xcframework.zip`
  (sha256 `2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c`).
  The framework in the app is the Apple Silicon part of the macOS slice of
  that archive (binary sha256 before thinning:
  `5ff3d6115d4e5e883c2b27082afd777804191cf2caed1456d08ea2e9578c4531`).
- License: MIT. Copyright (c) 2023-2026 The ggml authors.

### Silero VAD
- What: the model that finds speech in the audio
  (`ggml-silero-v6.2.0.bin`).
- From: https://huggingface.co/ggml-org/whisper-vad (a ggml conversion of
  https://github.com/snakers4/silero-vad).
- License: MIT. Copyright (c) 2020-present Silero Team.

### Background images
- The background called "Dis" is derived from a photograph published on
  Unsplash (https://unsplash.com/photos/5bakUnqvBo0) under the Unsplash
  License.
- The other backgrounds were made for Fonem.

## Downloaded by the app on first run

The speech models are not part of the app bundle. Fonem downloads the one you
choose from Hugging Face and can use a verified copy from Fonem’s GitHub
releases if needed. The app checks its size and SHA-256 before installing it in
`~/Library/Application Support/Fonem/Modeller`.

### NB-Whisper (Norwegian)
- From: https://huggingface.co/NbAiLab/nb-whisper-large and
  https://huggingface.co/NbAiLab/nb-whisper-medium
- By: the National Library of Norway (Nasjonalbiblioteket).
- License: Apache License 2.0.

### Edda v0.2 (Danish)
- Model by Danish Foundation Models, https://huggingface.co/danish-foundation-models/edda-v0.2
- GGML Q5_0 conversion by ladll, https://huggingface.co/ladll/edda-v0.2-ggml
- License: Apache License 2.0. Based on Whisper large-v3-turbo by OpenAI (MIT).

### KB-Whisper Large (Swedish)
- Model by the National Library of Sweden (KBLab), https://huggingface.co/KBLab/kb-whisper-large
- License: Apache License 2.0. Based on Whisper large-v3 by OpenAI (MIT).

### Whisper large-v3 and large-v3-turbo (multilingual)
- From: https://huggingface.co/ggerganov/whisper.cpp (ggml conversion of
  https://huggingface.co/openai/whisper-large-v3 and
  https://huggingface.co/openai/whisper-large-v3-turbo)
- By: OpenAI. Copyright (c) 2022 OpenAI.
- License: MIT.

## Used by the website

### glisse
- What: Liquid Glass components for React.
- From: https://www.npmjs.com/package/glisse
- License: MIT. Copyright (c) Kelvin Zhang.

### React
- From: https://react.dev
- License: MIT. Copyright (c) Meta Platforms, Inc. and affiliates.

### Inter and Instrument Serif
- What: the typefaces on the website.
- From: https://rsms.me/inter and https://github.com/Instrument/instrument-serif
- License: SIL Open Font License 1.1 (https://openfontlicense.org).

## MIT License (whisper.cpp, Silero VAD, Whisper, glisse, React)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## Apache License 2.0 (NB-Whisper, KB-Whisper, Edda)

Licensed under the Apache License, Version 2.0. You may obtain a copy of the
License at https://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
