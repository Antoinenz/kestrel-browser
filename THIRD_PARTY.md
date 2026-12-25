# Third-party work in Kestrel

What Kestrel borrows from others and keeps in this repository. Rust crates are not listed here; `Cargo.lock` names them.

## Kagi Bangs

- **What:** the list of bangs, as `crates/browser-core/src/bangs.tsv`
- **From:** `data/bangs.json` in <https://github.com/kagisearch/bangs>, at the commit named in `scripts/refresh-bangs.sh`
- **Changed:** rewritten as a compact table by `crates/browser-core/examples/bang-table.rs`. Searches that ran on Kagi run on DuckDuckGo, and entries that cannot be used are left out

> MIT License
>
> Copyright (c) 2024 Kagi Search
>
> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the "Software"), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all
> copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
> SOFTWARE.
