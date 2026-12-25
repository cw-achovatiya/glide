# Third-party notices

The licence texts of the Swift packages Glide is built with are inside the app, in `Contents/Resources/Licenses`.

## Speech models

None of these is inside the app. Glide downloads one from Hugging Face when you choose it in Settings > Voice.

| Model | Made by | Converted by | Licence |
|---|---|---|---|
| [Whisper Small](https://huggingface.co/openai/whisper-small) | OpenAI | [Argmax](https://huggingface.co/argmaxinc/whisperkit-coreml) | Apache 2.0, conversion MIT |
| [Whisper Large v3 Turbo](https://huggingface.co/openai/whisper-large-v3-turbo) | OpenAI | [Argmax](https://huggingface.co/argmaxinc/whisperkit-coreml) | MIT |
| [Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) | NVIDIA | [FluidInference](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |
| [Kokoro 82M](https://huggingface.co/hexgrad/Kokoro-82M) | hexgrad | [FluidInference](https://huggingface.co/FluidInference/kokoro-82m-coreml) | Apache 2.0 |

## Freefall

`ElementTable.swift` and `ElementReader.swift` follow Freefall's element list (https://github.com/walidboulanouar/freefall).

MIT License

Copyright (c) 2026 Freefall contributors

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

## OsmoDive

Several rules were written for Glide after reading OsmoDive (https://github.com/shreyvaughn/osmodive): the web address and typed-text checks in `SafetyGate.swift`, the no-AI command grammar in `Native/`, the slow reading scroll and windows by place, and the Codex provider design in `Codex.swift` (feature-off list, thread settings, text-only item allow-list). No file was copied.

MIT License

Copyright (c) 2026 Shrey Vaughn

The MIT licence text printed above applies to this notice in the same way.
