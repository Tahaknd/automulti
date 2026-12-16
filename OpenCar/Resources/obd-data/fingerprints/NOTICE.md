# Third-party data in `fingerprints/` — attribution and licence

Every `fingerprints/<brand>.json` file is adapted from **opendbc** (https://github.com/commaai/opendbc), commit
`8dfad633185787d992a6a36338124e0620210083` (retrieved 2026-12-17): the firmware answers in `opendbc/car/<brand>/fingerprints.py`, the
identification requests in `opendbc/car/<brand>/values.py` (`FW_QUERY_CONFIG`), the model names (`car_docs`),
WMIs and chassis codes of each platform. `vectors/fw_fingerprints.json` is our own, built on these files.

**Changes made.** Format conversion only, by `tools/import_opendbc.py`: Python byte strings to hex, opendbc's
`(Ecu, address, sub-address)` keys to named control units with a reply id (opendbc's own rule: 29-bit ids swap
source and target, 11-bit ids add the query's `rx_offset`), requests repeated per CAN bus merged into one, a
`session` flag on requests that leave the default session. No answer was added, removed or edited.

This notice is vendored into the apps together with the data (`tools/sync.py` copies it) and must stay with any
copy. opendbc's licence, as required by it:

```
Copyright (c) 2020, Comma.ai, Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```
