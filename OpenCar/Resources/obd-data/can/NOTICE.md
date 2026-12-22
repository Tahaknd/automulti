# Third-party data in `can/`: attribution and licence

Every `can/<file>.json` file is adapted from **opendbc** (https://github.com/commaai/opendbc), commit
`8dfad633185787d992a6a36338124e0620210083` (retrieved 2026-12-17): the DBC files in `opendbc/dbc/` and the ones
opendbc builds from fragments in `opendbc/dbc/generator/`. The decode vectors in `vectors/can_signals.json` were
computed with opendbc's own decoder; the match vectors and the rules in `tools/can_signals.py` are our own.

**Changes made.** Format conversion and leaving things out, by `tools/import_opendbc_can.py`: DBC text to JSON
(id as hex, signal layout, unit, range, value tables, counter/checksum role); radar, camera, ADAS, CAN FD, body and
low-speed bus files left out; messages longer than 8 bytes, multiplexed signals and signals reaching past their
frame left out. No layout, factor or offset was edited.


This notice is vendored into the apps together with the data (`tools/sync.py` copies it) and must stay with any
copy. opendbc's licence, as required by it:

```
Copyright (c) 2020, Comma.ai, Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```
