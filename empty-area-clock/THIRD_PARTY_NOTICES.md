# Third-Party Notices

本仓库包含或改编了以下第三方作品。完整来源说明见 [CREDITS.md](CREDITS.md)。

## Cookie Clock

- Source: `imkruma/cookie-clock` v2.0.0, in `noctalia-dev/community-plugins/cookie-clock`
  <https://github.com/noctalia-dev/community-plugins/tree/main/cookie-clock>
- Original Cookie Clock by elrondforwin; incorporates work from end-4's Illogical Impulse.
- License: GNU General Public License v3.0 or later (GPL-3.0-or-later).
- The repository's `LICENSE` file is the GPL-3.0 text; the adapted assets are in `faces/` and `thumbnail.webp`, and the clock rendering logic is adapted in `clock.luau`.

## Noctalia Wallpaper Depth

- Source: `noctalia-dev/official-plugins/wallpaper_depth` v1.0.7
  <https://github.com/noctalia-dev/official-plugins/tree/main/wallpaper_depth>
- Author: noctalia
- License: MIT (the adapted file is `depth_helper.py`)

MIT License

Copyright (c) noctalia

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

## Noctalia Wallhaven

- Source: `noctalia-dev/official-plugins/wallhaven` (`crop_stream.py`)
  <https://github.com/noctalia-dev/official-plugins/tree/main/wallhaven>
- Author: noctalia
- License: MIT (the adapted protocol handling is in `editor_stream.py`)
- Used for the pixel-stream companion socket/memfd/frame protocol; the editor uses it to show the current wallpaper full-screen and receive pointer drag events.

MIT License

Copyright (c) noctalia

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

## Desktop Lyrics

- Source: `alitura/desktop-lyrics` v1.2.2, in `noctalia-dev/community-plugins/desktop-lyrics`
  <https://github.com/noctalia-dev/community-plugins/tree/main/desktop-lyrics>
- Author: alitura
- License: MIT (approach/reference only; no source code copied)
- This project's placement code was independently written after studying the approach.

MIT License

Copyright (c) alitura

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

## ISNet-Anime (AI model)

- Model: `jellybox/isnet-anime` ONNX (`isnet-anime_1024.onnx`), derived from `skytnt/anime-seg`
  <https://huggingface.co/jellybox/isnet-anime>
- Revision: `d0fd06423030a3afc0c91651b1f1c5983a112a81`
- SHA-256: `f15622d853e8260172812b657053460e20806f04b9e05147d49af7bed31a6e99`
- License: Apache-2.0 (not bundled with this repository and not downloaded by the plugin; users install the model manually as described in the README).
- Copyright belongs to the ISNet / AnimeSeg authors and contributors.
- This plugin uses it for salient character/wing/hair segmentation instead of monocular depth.

## Depth Anything V2 Small (AI model, previous version only)

- Model: `onnx-community/depth-anything-v2-small`
  <https://huggingface.co/onnx-community/depth-anything-v2-small>
- Revision: `4472b7362082ad9968fee890ca0f1e5aca36b93d`
- SHA-256: `afb6a5c28f3b6bf1618c6e43f02073ef9dfdc70e937502d51603e57b0a1df10c`
- License: Apache-2.0 (used by earlier `empty-area-clock` versions, not downloaded by the current plugin).
- Copyright belongs to the Depth Anything authors and contributors.

## end-4 dots-hyprland

- Source: <https://github.com/end-4/dots-hyprland>
- License: GPL-3.0-or-later
- Used as conceptual inspiration (least-busy wallpaper placement); no QML/Python code copied.
- Also credited by Cookie Clock as the source of some original Cookie Clock work.
