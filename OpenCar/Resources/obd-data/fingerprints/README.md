# Model identification from control-unit firmware (`fingerprints/`)

One file per brand, `kind: fw_fingerprints`, imported from opendbc (MIT, see `NOTICE.md`) by
`tools/import_opendbc.py`. It answers "which model is this car?" from what its control units say about their
firmware: a car that answers the file's queries with answers a model lists is that model. It does not need the VIN,
and it confirms or narrows what the VIN says.

## Shape

| Key | Meaning |
|---|---|
| `queries[]` | the requests opendbc sends: `request` (hex, the last step), `response` (the positive-answer prefix; what follows it is the firmware answer), `prelude` (steps sent before: tester present, session), `session` (`non_default` when a prelude step leaves the default session — **the apps skip those**), `rx_offset` (11-bit reply id = request id + offset), `ecus` (control-unit types the query is for; empty = all) |
| `ecus[]` | control units: `key`, `type` (opendbc's type), `name` / `name_tr`, request id `tx`, reply id `rx`, ISO 15765-2 extended-address byte `sub` (Toyota units behind 750) or null |
| `models[]` | `id` (opendbc platform), `names` (marketing names with years), `firmware` (control-unit key → every answer seen on that model, hex), optional `wmis` + `chassis_codes` (VIN chars 1-3 and 7-8) |

## Reading a car

For every control unit of the brand file, send each query whose `ecus` names its type (or is empty), with
`session: "default"` only, to `tx` (with `sub`) and listen on `rx`. Strip the `response` prefix from a positive
answer: the rest is an observation `{tx, sub, data}`. A unit's identity read some other way (the VW part number
from `22 F187` in a module scan) is an observation `{tx, sub, text}`. All requests are reads: `22`, `1A`, `21`,
`09`; prelude steps `3E`, `10 01`, `10 81`.

## Matching

`tools/fw_match.py` is the reference; its docstring has the rules (exact answer, shared part-number token, VIN
chassis code; ranking; `recognised` / `ambiguous` / `none`). Every app implements it and must pass
`vectors/fw_fingerprints.json`.

## Coverage

opendbc collects these for cars it can drive, so coverage is mostly 2016+ North-American models with lane keeping
and adaptive cruise: VW group 32 platforms, Hyundai/Kia/Genesis 71, Toyota/Lexus 39, Honda/Acura 38, Subaru 15,
Ford 11, Chrysler/Jeep/Ram 10, Mazda 6, Nissan 4, Tesla 3, and single platforms of PSA, MG and Rivian. Renault,
Dacia, Fiat, BMW and Mercedes are not covered. A car that is not listed is not recognised; that is not an error.
