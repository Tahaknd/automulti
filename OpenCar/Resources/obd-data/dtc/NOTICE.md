# DTC data — origin and licence

## `generic_dtc.json` — generic code titles

| | |
|---|---|
| Origin | [foerbsnavi/OBDex](https://github.com/foerbsnavi/OBDex), files `data/generic/*_enriched.yaml`, field `title.en` |
| Imported revision | commit `9ba1ffa095f3140d9e21b985b322ddea3134bb60` (2026-11-07), imported 2026-12-11 |
| Licence of the data | **CC0 1.0 Universal** — the repository's `LICENSE-DATA` file. OBDex's code is MIT (`LICENSE-CODE`); none of it is used or shipped here |
| Licence text | https://creativecommons.org/publicdomain/zero/1.0/legalcode |
| What is taken | English titles only (9,532 codes). Descriptions, causes, symptoms and the German text are not imported |

`LICENSE-DATA` states, in full scope: "This dedication applies to the data files contained in this repository (YAML,
JSON, schema files describing OBD-II codes and PIDs)."

CC0 asks for no attribution; OBDex is credited anyway: *OBD-II code data: [obdex](https://github.com/foerbsnavi/obdex) (CC0-1.0)*.

### Regenerating

```
git clone --depth 1 https://github.com/foerbsnavi/OBDex <new empty directory>
python3 -I tools/import_obdex.py <path to the clone>          # rewrites dtc/generic_dtc.json
python3 -I tools/import_obdex.py <path to the clone> --check  # exit 1 if the file on disk differs
```

The importer is standard-library only, reads the YAML as text and executes nothing from the clone. Its output is
deterministic (codes sorted, one per line). Titles are taken unchanged apart from whitespace clean-up.

### What is in the file, and what is not

| Range | Codes | Remark |
|---|---|---|
| P0000–P0FFF | 3,704 | `P0FFF` is left out: upstream carries only a placeholder ("Not Documented - No Defined Meaning") |
| P2000–P2FFF | 3,495 | |
| P3400–P3FFF | 155 | P3400–P34C8 |
| B0000–B0FFF | 323 | 134 marked `confidence: unverified` |
| C0000–C0FFF | 626 | 148 marked `confidence: unverified` |
| U0000–U0FFF | 1,055 | |
| U3000–U3FFF | 174 | marked `confidence: low`: the range is reserved in SAE J2012 (2002) and assigned by later revisions |

- **Manufacturer-specific codes are deliberately absent**: P1xxx, P3000–P33FF, B1xxx/B2xxx, C1xxx/C2xxx, U1xxx/U2xxx.
  The same code means different things for different makes, so a generic list must never be applied to those
  ranges (`dtc_rules.json` classifies every code). They need per-make sources with clear provenance.
- **`confidence: unverified` (282 body/chassis codes)**: at import time these titles could not be confirmed against a
  second, independent, permissively licensed list (the other titles of the same ranges matched one). OBDex's own
  README says that 276 chassis and body codes "appear in none of the public J2012 title lists". Several read like
  one manufacturer's use of the number (for example `C0050`) rather than an ISO/SAE definition. Show them as
  unconfirmed. The list of identifiers lives in `tools/import_obdex.py` (`UNVERIFIED`) and must be reviewed on every
  re-import.
- Turkish titles are authored by the project in a separate file; OBDex has English and German only.

### Quality check done at import (2026-12-11)

The titles were compared, as a test oracle only (nothing copied), with fabiovila/OBDIICodes (MIT, 2,131 common P
codes), todrobbins/dtcdb (MIT, 467 common P0 codes) and Wal33D/dtc-database (MIT, 9,249 common generic codes of
all four letters). No off-by-one shift was found in any range (the failure mode of some public lists). Differences
are wording only: OBDex follows newer revisions ("Sensor A Circuit" instead of "Circuit Malfunction", "EVAP
System", "EGR A Flow", "AIR System"), and it has titles for codes the older lists still show as reserved.

### Caveat: where generic titles come from

Generic DTC titles originate in SAE J2012 / ISO 15031-6, which remain copyrighted by their publishers. The titles
are short factual descriptors of what a code identifies. This project ships them from a CC0-dedicated dataset and
does **not** copy SAE or ISO documents; SAE J2012 (2002 edition) was consulted only for the code format, the
controlling-body ranges and the group headings, which are re-expressed as facts in `dtc_rules.json`. A repository's
CC0 or MIT grant can only cover what its author could license; short factual code titles are widely treated as not
copyrightable, but this has not been confirmed by counsel and is not legal advice.

## `dtc_rules.json`

Facts (bit layout, ranges, groups) from SAE J2012 APR2002 as published by Public.Resource.Org. Failure-type-byte
names: Bitwerk VAGKit (MIT, © 2026 Bitwerk contributors, https://github.com/K1ngOfPugs/Bitwerk) — the wording
already shipped in the desktop app. Status-bit identifiers: udsoncan (MIT, © 2017 Pier-Yves Lessard,
https://github.com/pylessard/python-udsoncan). Failure types `2B` and `9A` are known only from a GPL-2.0 list and
are not included. Every entry names its source; see the `sources` block of the file.
