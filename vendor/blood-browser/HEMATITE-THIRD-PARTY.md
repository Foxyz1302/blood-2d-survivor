# Third-party material

The [MIT license](LICENSE) covers Hematite's own code. The work below keeps its own terms.
If you ship a game with Hematite, ship these notices with it.

| What | Where | Terms |
|---|---|---|
| [Blood Browser](https://github.com/context-dot-dev/blood-browser) by Context.dev and contributors, commit [`6a78217`](https://github.com/context-dot-dev/blood-browser/tree/6a7821737678acbe876a596810fd1e178767238e/pkg): the HTML parser, CSS engine, layout, fonts, rasterizer, painter and AVIF decoder | `vendor/blood-browser`, and the CSS timing in `hematite/motion.blood`, adapted from its `web/anim_css.blood` | [MIT](vendor/blood-browser/LICENSE) |
| [RmlUi](https://github.com/mikke89/RmlUi) by CodePoint Ltd, Shift Technology Ltd, the RmlUi Team and contributors: box containment and reverse stacking order, after `Element::IsPointWithinElement` and `Context::GetElementAtPoint` | `hematite/document.blood` | MIT, text below |
| Built-in fallback font, a renamed subset of Liberation Sans | `vendor/blood-browser/fonts/fallback_data.blood` | [SIL Open Font License 1.1](vendor/blood-browser/fonts/OFL.txt) |
| Unicode character data; ICU word lists for Thai, Khmer and Burmese | `vendor/blood-browser/fonts/unidata.blood`, `unorm`, `layout/thai_data.blood`, `layout/sea_words_data.blood` | [Unicode License V3 and the lists' own notices](vendor/blood-browser/UNICODE-LICENSE.txt) |
| Numeric tables of the AV1 specification | `vendor/blood-browser/avif` | [Notice of the Alliance for Open Media](vendor/blood-browser/avif/NOTICE) |
| Counter styles from the W3C's Ready-made Counter Styles | `vendor/blood-browser/layout/counter_sets.blood` | [W3C Software and Document License](vendor/blood-browser/THIRD-PARTY.md#w3c-software-and-document-notice-and-license) |
| Encoding tables and named characters of the WHATWG standards | `vendor/blood-browser/html/encoding_tables.blood`, `entities_table.blood` | BSD 3-Clause, text below |
| [Blood](https://github.com/anomalyco/blood)'s `brotli`, `color`, `image` and `xml` packages, and its standard library | fetched when you build, not in this repository | MIT, copyright 2026 Anomaly; see the notices that come with your compiler |

`vendor/blood-browser/THIRD-PARTY.md` is upstream's own list for the whole browser. It also names
parts that are not included here.

The first commit of this repository adds the vendored packages unmodified, so
`git diff 3c2a638 -- vendor` shows every change Hematite made: private CSS fields are read through accessors, for
Blood 0.0.23; `css.transform_ops` and `paint.glyph_mask` are exported; and two helpers that extended `std` types in
`layout` are plain functions, because Blood refuses such extensions in packages that a project downloads; and partial layout asks a container again
when the widths it was given are no longer known (`Work.asked`), which upstream misses; and `css.changed_among` compares only the properties it is asked for.
Upstream's separate test files are left out.

The scenes, icons and interfaces in `examples/` were made for this repository and are under its MIT license.

## RmlUi

MIT License

Copyright (c) 2008-2014 CodePoint Ltd, Shift Technology Ltd, and contributors
Copyright (c) 2019-2026 The RmlUi Team, and contributors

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

## WHATWG standards

Copyright © WHATWG (Apple, Google, Mozilla, Microsoft).

Redistribution and use in source and binary forms, with or without modification, are permitted
provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of conditions
   and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions
   and the following disclaimer in the documentation and/or other materials provided with the
   distribution.
3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse
   or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR
IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR
CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER
IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF
THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
