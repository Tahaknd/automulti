# DTC data — origin and licence

## `generic_dtc.json` — generic code titles

| | |
|---|---|
| Origin | [foerbsnavi/OBDex](https://github.com/foerbsnavi/OBDex), files `data/generic/*_enriched.yaml`, field `title.en` |
| Imported revision | commit `9ba1ffa095f3140d9e21b985b322ddea3134bb60` (2026-11-07), imported 2026-12-11 |
| Licence of the data | **CC0 1.0 Universal** — the repository's `LICENSE-DATA` file. OBDex's code is MIT (`LICENSE-CODE`); none of it is used or shipped here |
| Licence text | https://creativecommons.org/publicdomain/zero/1.0/legalcode |
| What is taken | English titles only. Descriptions, causes, symptoms and the German text are not imported |
| Checked against | SAE J2012-DA, Digital Annex, December 2018 (licensed copy held by the project owner; © 2018 SAE International). Facts only — the annex is **not** included in this package and none of its text is reproduced |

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
deterministic (codes sorted, one per line). It applies `tools/j2012da_review.json` (see below) and stops when an
entry of that review no longer fits the upstream data, so a re-import cannot silently undo the check.

### What the titles are

Titles are **OBDex's (CC0) plus our own wording, checked code by code against SAE J2012-DA (Dec 2018)**:

| Part | Codes | Text | `source` in the file |
|---|---|---|---|
| OBDex title, meaning confirmed by the annex | 9,169 | OBDex, unchanged apart from whitespace | `obdex` (default) |
| OBDex title with its qualifier corrected (bank, instance letter, circuit vs. sensor, particulate filter not diesel-only, …) | 80 | OBDex's, edited by AutoMulti | `obdex#corrected by AutoMulti against sae_j2012da` |
| Code assigned by the annex, missing from OBDex (B3A00–B3A5B) | 92 | written by AutoMulti from the annex's facts | `sae_j2012da#own wording` |

All 9,341 codes are exactly the codes the annex assigns, and all carry `confidence: "standard"`.

| Range | Codes | Remark |
|---|---|---|
| P0000–P0FFF | 3,704 | nothing in P0Fxx is assigned |
| P2000–P2FFF | 3,495 | |
| P3400–P34FF | 155 | P3400–P34C8 |
| B0000–B0FFF | 189 | B0001–B0134 |
| B3A00–B3AFF | 92 | own wording |
| C0000–C0FFF | 478 | C00xx, C05xx, C06xx |
| U0000–U0FFF | 1,054 | |
| U3000–U3FFF | 174 | U30xx, U35xx |

- **Manufacturer-specific codes are deliberately absent**: P1xxx, P3000–P33FF, B1xxx/B2xxx, C1xxx/C2xxx, U1xxx/U2xxx.
  The same code means different things for different makes, so a generic list must never be applied to those
  ranges (`dtc_rules.json` classifies every code). They need per-make sources with clear provenance.
- **283 OBDex titles were removed** (282 body/chassis titles that had been marked `unverified`, plus U0500): the annex
  leaves those codes ISO/SAE reserved and OBDex marks none of them as manufacturer-specific. Several match one
  maker's use of the number (GM's C0035–C0050 wheel-speed numbering), so a generic title would mislead. The rule
  in the importer: an OBDex code that the annex does not assign is dropped.
- `tools/j2012da_review.json` holds the facts of the check: the assigned codes as ranges, the 80 corrected titles
  and the 92 added titles (both in our wording). It contains no annex text.
- Turkish titles are authored by the project in a separate file with the same key set; OBDex has English and German
  only. The 172 corrected or added titles were translated by hand from the new English wording.

### Quality check done at the first import (2026-12-11, before the J2012-DA check)

The titles were compared, as a test oracle only (nothing copied), with fabiovila/OBDIICodes (MIT, 2,131 common P
codes), todrobbins/dtcdb (MIT, 467 common P0 codes) and Wal33D/dtc-database (MIT, 9,249 common generic codes of
all four letters). No off-by-one shift was found in any range (the failure mode of some public lists). Differences
are wording only: OBDex follows newer revisions ("Sensor A Circuit" instead of "Circuit Malfunction", "EVAP
System", "EGR A Flow", "AIR System"), and it has titles for codes the older lists still show as reserved.

### Caveat: where generic titles come from

Generic DTC titles originate in SAE J2012 / ISO 15031-6, which remain copyrighted by their publishers. The titles
are short factual descriptors of what a code identifies. This project ships them from a CC0-dedicated dataset plus its own wording and
does **not** copy SAE or ISO documents; SAE J2012 (2002 edition) was consulted for the code format, the
controlling-body ranges and the group headings, and SAE J2012-DA (December 2018, licensed) for which codes are
assigned, what each must mean and the failure type bytes — all re-expressed as facts. The annex licence permits
one derivative work carrying the notice "© 2018 SAE International"; that notice is given here and in the
`sae_j2012da` source entries. A repository's
CC0 or MIT grant can only cover what its author could license; short factual code titles are widely treated as not
copyrightable, but this has not been confirmed by counsel and is not legal advice.

## `dtc_rules.json`

Facts (bit layout, group headings) from SAE J2012 APR2002 as published by Public.Resource.Org. Controlling-body
ranges, failure type byte values and their categories (`failure_categories`) checked against SAE J2012-DA
(December 2018; © 2018 SAE International; facts only). Failure-type-byte names: Bitwerk VAGKit (MIT, © 2026
Bitwerk contributors, https://github.com/K1ngOfPugs/Bitwerk) — the wording already shipped in the desktop app —
for the IDs it has; our own wording for 28, 82 and the 16 IDs added from the annex. Status-bit identifiers:
udsoncan (MIT, © 2017 Pier-Yves Lessard, https://github.com/pylessard/python-udsoncan). Every entry names its
source; see the `sources` block of the file.
