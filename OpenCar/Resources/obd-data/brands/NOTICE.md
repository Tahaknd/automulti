# Third-party data in `brands/` — attribution and licences

Three kinds of files in this directory are not AutoMulti's own work under the package's own licence. This notice
is vendored into the apps together with the data (`tools/sync.py` copies it) and must stay with any copy.

## 1. OBDb — files named `obdb_*.json` (CC-BY-SA-4.0)

**Attribution.** The files listed below, and their golden vectors `vectors/brands_<brand>_obdb_*.json`, are
adapted from the vehicle signal sets of **OBDb** — © OBDb contributors, https://github.com/OBDb — licensed under
the Creative Commons Attribution-ShareAlike 4.0 International licence
(https://creativecommons.org/licenses/by-sa/4.0/, legal code https://creativecommons.org/licenses/by-sa/4.0/legalcode).

**Licence of the adapted files.** Each `obdb_*.json` file and each `brands_<brand>_obdb_*.json` vector file is
itself licensed **CC-BY-SA-4.0** (the top-level `"license"` field says so). They are a separate, clearly marked
part of this package: the rest of the package is not under CC-BY-SA, and nothing from these files is merged into
the other files (`tools/validate.py` enforces the separation). Whoever redistributes or adapts these files must
keep this attribution, state changes, and license adaptations under the same licence.

**Changes made.** Format conversion only, done by `tools/import_obdb.py` (description: `tools/IMPORTERS.md`):
OBDb's `signalsets/v3/default.json` commands were converted to this package's brand-file format — header /
reply addresses to CAN ids, `cmd` to service + request, each signal's `fmt` (bit index, length, sign, byte
order, multiplier, divisor, offset, null bounds, value map, unit) to a formula in `FORMULA.md` notation with
units, ranges, enumerations and `valid_if`. Commands that several OBDb repositories (a make and its models)
share were merged into one row; `models`, `years`, `confidence` and the notes were derived from OBDb's `filter`,
`dbg` and `dbgfilter` fields. OBDb's signal names and descriptions are kept as written; unit names are written
as in the rest of the package (`ohms` → `Ohm`, `celsius` → `°C` ...). Not converted: K-line commands,
`synthetics`, `signalGroups`, layout-capture placeholders, service 01 commands that repeat the package's
standard PID table with the same decoding, signals whose null bounds leave no value, and a few field shapes the
formula language cannot express; each file's `notes` counts them. The vectors are OBDb's recorded test frames
(`tests/test_cases/**`), ISO-TP reassembled, with the expected values recomputed exactly from OBDb's rule and
checked against OBDb's own expectations. No warranty: OBDb data is written by volunteers; nothing in these files
was verified on a car by AutoMulti.

**Source revisions.** Retrieved 2026-12-11 by shallow clone of each repository's default branch; the commit of
every repository a file was made from is recorded in that file's `sources` and in the table at the end.

**OBDb's request to people building with its data.** Every OBDb signal set carries this notice: products that
ship OBDb data are asked to get in touch with the maintainers before launch (support@clutch.engineering, and the
Pelican Discord linked from https://github.com/OBDb) and to credit OBDb as described there. The project owner
has contacted the maintainers (owner's statement, 2026-12-11).

### Files

| File | ECUs | Parameters | of which confirmed by an OBDb driver (`from_repo`) | unconfirmed or disputed (`low`) | OBDb repositories |
|---|---|---|---|---|---|
| `brands/bmw/obdb_bmw.json` | 16 | 261 | 215 | 46 | 42 |
| `brands/fiat/obdb_fiat.json` | 14 | 68 | 13 | 55 | 23 |
| `brands/ford/obdb_ford.json` | 18 | 505 | 430 | 75 | 46 |
| `brands/honda/obdb_honda.json` | 16 | 120 | 94 | 26 | 24 |
| `brands/hyundai_kia/obdb_hyundai_kia.json` | 18 | 222 | 154 | 68 | 68 |
| `brands/mercedes/obdb_mercedes.json` | 14 | 124 | 24 | 100 | 28 |
| `brands/nissan/obdb_nissan.json` | 17 | 600 | 418 | 182 | 29 |
| `brands/psa_opel/obdb_stellantis.json` | 25 | 866 | 388 | 478 | 19 |
| `brands/renault/obdb_renault_engine.json` | 1 | 550 | 212 | 338 | 14 |
| `brands/renault/obdb_renault_other.json` | 16 | 809 | 328 | 481 | 19 |
| `brands/toyota/obdb_toyota.json` | 33 | 732 | 564 | 168 | 67 |
| `brands/vag/obdb_vag_engine.json` | 1 | 1035 | 858 | 177 | 75 |
| `brands/vag/obdb_vag_other.json` | 24 | 862 | 606 | 256 | 88 |
| `brands/vag/obdb_vag_transmission.json` | 1 | 338 | 318 | 20 | 64 |
| **14 files** | | **7092** | **4622** | **2470** | 455 distinct |

### Vector files (in `vectors/`, same licence)

| File | Target | Vectors |
|---|---|---|
| `vectors/brands_bmw_obdb_bmw.json` | `brands/bmw/obdb_bmw.json` | 200 |
| `vectors/brands_fiat_obdb_fiat.json` | `brands/fiat/obdb_fiat.json` | 27 |
| `vectors/brands_ford_obdb_ford.json` | `brands/ford/obdb_ford.json` | 200 |
| `vectors/brands_honda_obdb_honda.json` | `brands/honda/obdb_honda.json` | 95 |
| `vectors/brands_hyundai_kia_obdb_hyundai_kia.json` | `brands/hyundai_kia/obdb_hyundai_kia.json` | 200 |
| `vectors/brands_mercedes_obdb_mercedes.json` | `brands/mercedes/obdb_mercedes.json` | 27 |
| `vectors/brands_nissan_obdb_nissan.json` | `brands/nissan/obdb_nissan.json` | 200 |
| `vectors/brands_psa_opel_obdb_stellantis.json` | `brands/psa_opel/obdb_stellantis.json` | 200 |
| `vectors/brands_renault_obdb_renault_engine.json` | `brands/renault/obdb_renault_engine.json` | 200 |
| `vectors/brands_renault_obdb_renault_other.json` | `brands/renault/obdb_renault_other.json` | 200 |
| `vectors/brands_toyota_obdb_toyota.json` | `brands/toyota/obdb_toyota.json` | 200 |
| `vectors/brands_vag_obdb_vag_engine.json` | `brands/vag/obdb_vag_engine.json` | 200 |
| `vectors/brands_vag_obdb_vag_other.json` | `brands/vag/obdb_vag_other.json` | 200 |
| `vectors/brands_vag_obdb_vag_transmission.json` | `brands/vag/obdb_vag_transmission.json` | 200 |

## 2. Renault CAN addressing table — `renault/can_ecus.json`

`brands/renault/can_ecus.json` lists request / response CAN id pairs, diagnostic addresses and ECU names for
Renault-group cars. These **facts** were extracted from the file `src/ddt4all/resources/projects.json` of
**ddt4all** (https://github.com/cedricp/ddt4all, commit `7f3eae955b76`), a program licensed under the GNU
General Public License v3.0 (https://www.gnu.org/licenses/gpl-3.0.html). Only addressing facts were taken — CAN
ids, diagnostic addresses and ECU names. No ddt4all source code, no ECU definition (DDT) files, no requests,
screens or parameter definitions are in this package. The table reached this package through the desktop
engine's `knowledge/renault_can_ecus.json` (extracted 2026-11-11); its per-vehicle project lists are not
included. Use was cleared by the project owner on 2026-12-11 (`docs/knowledge/00_CODEBASE_AUDIT.md`, AUD-47).
The file is not an `obdb_*` share-alike pack and carries no `license` stamp; its `sources` entry names ddt4all,
the commit and the licence.

## 3. Coding features — `<brand>/features.json`

`brands/vag/features.json` (kind `coding_features`) maps named features to bits of a module's long coding. It is
not an `obdb_*` share-alike pack and carries no `license` stamp; every source is named in its `sources` block
with its licence, and each feature and variant says which sources it rests on.

**vibesODB2 (MIT), data.** 80 single-bit definitions (VAG address, coding length, VIN chassis codes, byte, bit
and the label name, which is kept as an alias) come from the **vibesODB2** community coding label packs
(https://github.com/orviwan/vibesODB2) as packaged by **Bitwerk VAGKit** `label-packs.json`
(https://github.com/K1ngOfPugs/Bitwerk, MIT, © 2026 Bitwerk contributors). They reached this package through
the desktop engine's `knowledge/vag_label_packs.json`. Changes made: converted to the `coding_features` shape
(one variant per label, `origin` names the pack and label), labels with the same meaning on different platforms
grouped under one feature, names and descriptions rewritten in English and Turkish, a confidence level added.
The upstream calls these definitions community data, unverified; AutoMulti confirmed none of them on a car.

```
MIT License

Copyright (c) 2026 vibesODB2 Contributors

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
```

**Facts only, no licence stated.** The other sources of the file are a GitHub repository without a licence
file (`mrfixpl/audi-rmc-coding-adaptation-datasets`), scan pages of vagcode.info, coding guides of
vag-coding.net and one OBDeleven forum thread. From these only facts were taken — which byte and bit of which
module's coding stands for which function, the coding length, the part number it was seen on — and written in
our own words; no text, table or label file was copied. Their bit labels originate in diagnostic tools' label
files, which are not in this package. `docs/knowledge/SOURCES.md` lists each page with its retrieval date.

## OBDb repositories and commits

All under https://github.com/OBDb/. `<name>` → commit.

- `Alfa-Romeo` `5b7e950aac2faed7bc758b0b871a88781c5ecc66`
- `Alfa-Romeo-Giulia` `896f6b39b9652eef9b92c36c2b858907c27d2125`
- `Alfa-Romeo-MiTo` `27a976a6ab4ba866ce017c866431d02514bea0b6`
- `Audi` `13997b7a800363b407a1d3611c3532a785a662d2`
- `Audi-A1` `2b8c695dc9aec3624ca72e276bb586737a4f4c0e`
- `Audi-A3` `03035d673cfa897cec34097fee1db142f751e1d1`
- `Audi-A3-e-tron` `6c6d595fc8cb41b1946b45832a0db34c5d879138`
- `Audi-A4` `bcf6cb0837731ff601f7ae181e89d950c036f7cf`
- `Audi-A5` `6fdb4b8147131e0f45a732ec32b4e224282a60fc`
- `Audi-A6` `31e3e2622b40b74a58e764bd0bb59812c0eaaf01`
- `Audi-A7` `9c9048b29238a8cccaee2a40969512daadab3912`
- `Audi-e-tron` `0a7f9433f25a2ca198fe4e3d43beeb838e8f77c4`
- `Audi-e-tron-GT` `1013f8131ed3ad74b0f1feb0f08e065e446fd45e`
- `Audi-Q2` `56439ccff25698ec17facfbb59da68fe78292e12`
- `Audi-Q3` `07111a0da63fe455a3755fa4325ecbc18908179c`
- `Audi-Q4-e-tron` `7d2aa0b040352c96f77c00920564d08392a29f3e`
- `Audi-Q5` `e5821510bf6888fcd1ef18def38ede615e7091c3`
- `Audi-Q6-e-tron` `965a8182f705f94c957e18b97fad5b71a4a0ce9c`
- `Audi-Q7` `52e1fb7c33cc5cdb3c38e994ea9bd2e5d314ded9`
- `Audi-Q8` `11a508aed5e8f22bf1d1abaa65a195191552f818`
- `Audi-Q8-e-tron` `f77e49fffa0f3cbfb9b40d51932cfc12a9cef9ea`
- `Audi-RS-3` `a2f068562ec53384a81da061e38662e93305cfb5`
- `Audi-RS-5` `c0fd308c46a0a5fb4e5c218827a8c8d9d5da8603`
- `Audi-RS-6` `2bc0e0ba1528474d6b685d01b82e5c20e99479af`
- `Audi-RS-e-tron` `3dd1a9e586482f7b72ac469f0a17826de663557e`
- `Audi-S3` `3cacfd19d4b38754c820bd7cdeb42bd71c7dfbb0`
- `Audi-S4` `7167d5eacaf993e35395c4cb047d707ce6618ac6`
- `Audi-S5` `b7952265b08d53acb0f8224947d187f37a74bde0`
- `Audi-S6` `6f62014894df05b31aca214d7098c6f9723ce057`
- `Audi-S8` `851c10fad3d8999aac23841bd4b6089d5a9331a1`
- `Audi-SQ2` `6bba32dc930caf80735b52381cbdd7ce12c9d785`
- `Audi-SQ5` `c874f11702e76d0d5d4802d40d409996596cae08`
- `Audi-SQ7` `ddcf996198d8ceadcb3df428548f39ba19fd1f75`
- `Audi-SQ8` `c1948cbcb36b8ce4822f730abd2aa23efda65f0c`
- `Audi-TT` `4ab86982825db29c350ac7082a2d702909f3781b`
- `Audi-TTS` `caa0019f94b9a0de1339a7b992770f92c63cc593`
- `BMW` `a9f614285919ef2fef8cb4a5e8cb737a261ff193`
- `BMW-1-Series` `ede84928ea4d01f9e3128d2a67701f6e8cdc1665`
- `BMW-2-Series` `960f9023122339ddac5d07507a844a0870f58575`
- `BMW-2-Series-Plug-in-Hybrid` `1afe7e7401d5b5720fcc4b6ab10b789e47bba1e0`
- `BMW-3-Series` `3aaca2c7efa6dc17e2db061b1d6412bd0097bda9`
- `BMW-3-Series-eDrive` `c9390bbec8546088c5fb80c30142d403b7e5cbc7`
- `BMW-4-Series` `0aae2699fdeb9de7f73af52ebba440c634b2d006`
- `BMW-5-Series` `95c05be3bed89a863c29bf3e2750449c4429e90d`
- `BMW-6-Series` `b85a5cba9c7a5b7d03773792a266d0f8dfddc5b8`
- `BMW-6-Series-Gran-Coupe` `78f67eb549106cdcf1437057cf11fcd64358e8c0`
- `BMW-6-Series-Gran-Turismo` `ec7a5ea10da7e36932ed921cdc3d6f6db165b64d`
- `BMW-7-Series` `4378cdd8fb3ecb6d502c92b24f2b029f709805b0`
- `BMW-ALPINA-XB7` `071ab50f8437dbaa4c4008a4f838a7c0b7824f40`
- `BMW-i3` `08d6795fc7c719c7a3f33cb4a3eb777d1374ffe3`
- `BMW-i3s` `a0b9764225db85993b1f32cb2b2b3f3121589126`
- `BMW-i4` `5484c98d9847a7a09837cc269ef3983ed8bf2a31`
- `BMW-i5` `07e402feb3fae728800833ac3558f94531934825`
- `BMW-i8` `144dfa2bc04c0d53512db35ab93ef939541f6732`
- `BMW-iX` `8395e3ec086eb11e052d414e86df02cf8202bf8f`
- `BMW-iX1` `a984866587238d362008a0c01051e99b66b18e50`
- `BMW-iX3` `9510e73797c976b4670daef43007d49495d507f2`
- `BMW-M2` `ef2690ac1521e68ce35156a2896d1ed7f97e384d`
- `BMW-M3` `2bc5f6ffb1d46c7975a793de76e2f54f1605d4b6`
- `BMW-M3-CS` `7a9fe9021cf87ad9cf5e400c81470c617551a35d`
- `BMW-M4` `7bdb47cb8168f749bd6b4f88b58f04108ea305b4`
- `BMW-M5` `4243776fd1ee87119f3a903b73e73cecf52666f6`
- `BMW-X1` `9a93dd79f5b74766684674d2721e378677430b94`
- `BMW-X2` `bf0c84c425d47e80884e3e76b18d628314febeee`
- `BMW-X3` `d76cc8d5ed7f27f295cc46d35b47f2fad3173eb8`
- `BMW-X4` `87deeef0bd006655fdf64646b8d5398a0dc20603`
- `BMW-X5` `f5b9d90b21ce704022250edbcc7d15e618cd9d53`
- `BMW-X5-M` `525139c5dd1661ee0ad5fa97e2a9f725d24c89ef`
- `BMW-X6` `c9029739c8b15e80caf9ebdaadbebeef9fd0312b`
- `BMW-X7` `6bc1b162bafb854e54c6babad692faf11e17e1dc`
- `BMW-XM` `6e681b9e4e7b47340f21eab0135efc5a4d1cdb15`
- `BMW-Z4` `c6efdd193ab9a64ddfedaaa0c89836dbd8f1c5ab`
- `Citroen` `1184de498f72066824ab36a47e80e02c2c8ffc62`
- `Citroen-eC4-X` `c9e8b400ac94ac6fb4098eb27295fa0447952af4`
- `Cupra` `f4f4f44076cd36ab56d295e0beb6cb67a03ee7b4`
- `Cupra-Born` `78283eb54eb2c8c733bb4d44ea18f07ba7bdbf98`
- `Cupra-Formentor` `f1c7ffc85a0b1451cfee689e6be6b7434b1fc559`
- `Cupra-Leon` `7bae87ffbfe440c55cb42845e5451ba2e4bc5682`
- `Cupra-Tavascan` `0f4cdf57d41cbabf2412fa2fc8041435ee6d0829`
- `Cupra-Terramar` `c463ceb3d76238968a520c73fbc694b5c75209db`
- `Dacia` `eb93c327772ec9e1b1a8f4eba448a7277ed86352`
- `Dacia-Dokker` `a9db188cb3084093a7248d4f2b88d20f54bb438a`
- `Dacia-Duster` `258bcaff467c0d98163fac3e5f0c3749f271838d`
- `Dacia-Sandero` `3ad65a5a655950306bc388c7f081ef6242915ed7`
- `Dacia-Spring` `b4f8d64513189a1626511cc5af07c644766846ea`
- `DS` `115f0e2948b3c570d55b3947de2bd7806214fc8e`
- `Fiat` `3885af30d0d7a06a7dd52b6daf41a3b993814ad5`
- `FIAT-500` `c0aeac1387c54b39abfd8dbe91985a6a2de58d29`
- `FIAT-500X` `87f99898bf7dc88e47f5b1795947192b78f106e5`
- `FIAT-Bravo` `21e74cb699c13b31aa51e5847280ccd255bff368`
- `FIAT-Fastback` `f2dd1e0e708b2de1df683702c2d9d15fed11cf2b`
- `FIAT-Panda` `bfd3da90b4e389b97977121266129fc2dc56fe01`
- `FIAT-Qubo` `0b08dfca27d04e0da4425af06a03009eb7a4c805`
- `Ford` `9cded5df6fac07b15f54a6dbd2c77d511480b5cf`
- `Ford-B-Max` `3856235f36b9a9937e73d6c202efe2ad98de7caa`
- `Ford-Bronco` `1288ad87ae371e7e25c2120dcb071c3e446bbd39`
- `Ford-Bronco-Sport` `57ec9196f3c4522ddb8823356b9453087e1825de`
- `Ford-C-Max` `ceaac9e00d0fb278bfcd4dc6cad237838ba3bf72`
- `Ford-C-Max-Energi` `7f889e1400f3cf7d316806f4228f00876ea59c5b`
- `Ford-C-Max-Hybrid` `61cd014cd8346775fdf948e0f4aed71c9e0b9b1d`
- `Ford-Crown-Victoria` `64771f2330cf30a5119ad04ca85df1936634aa01`
- `Ford-E-Series` `849202c5f1fe0868f312f5a29971f639c70c285e`
- `Ford-E-Series-Wagon` `35dfb191c13db84e72458773bfab7e358a708df0`
- `Ford-EcoSport` `77858c714f0c204cae8bae27f253682934eabb42`
- `Ford-Edge` `aa96b7e730fc02e6386dc279334ad854417c1cfd`
- `Ford-Escape` `d89c4ea9a5df05a359ff1fa642e638f46ebfda00`
- `Ford-Everest` `7c6f95a96d22152d2d3d7230e86b9b8c100567cc`
- `Ford-Expedition` `8ebbaf636e3a8720418b97b2f7ca35320c98574f`
- `Ford-Explorer` `a110f0855ea7e6a998ccaeb1518981b794ecc7ff`
- `Ford-Explorer-Sport-Trac` `2f7b0a98550840b19cc6c050701201a1f967d35e`
- `Ford-F-150` `f54a4ae56947b462c0ae66c1c115966b3240c8ab`
- `Ford-F-150-Lightning` `959f87dd095a824274eb358207abfcb806c29748`
- `Ford-F-250` `412c20c834881dd98e8cd7b765ed38d3c3ef434a`
- `Ford-F-350` `75daafed9f4cf06c82fcf69a21b3ee66df644125`
- `Ford-Fiesta` `a294339469aac97c867ea63a25e8d46bc9b34b88`
- `Ford-Flex` `7c685deaab96d63ac7659a646214921826972c1f`
- `Ford-Focus` `e6499ee0707d5a6f3c788d4fd5011f95413794e8`
- `Ford-Focus-Electric` `d3ef6600bbe9e58bee33dd917a54bb985df31d7a`
- `Ford-Focus-RS` `f94e6801051a1b8f0ce7f8e0b79344d71a6b7978`
- `Ford-Focus-ST` `2a33fe99b2ab0392fdfd3b83d1b9b7149074a3ee`
- `Ford-Fusion` `e7c5a1c1c7f360d73e5bfad72349fd1ba728ed36`
- `Ford-Fusion-Energi` `808475d069f8b9cbe3a702f231c5db573ca66d57`
- `Ford-Fusion-Hybrid` `602b81979ba2193094e3e9230ca4b8026a8faf5b`
- `Ford-Ka` `784f93fa8d7808e5dcba213275e8c02673983cb5`
- `Ford-Kuga` `38a335e41b892d6cc2ed0f5e905246db2d48cae9`
- `Ford-Maverick` `5c338a5c7d6ce1928f29ae01eaa44f03d8f65d0f`
- `Ford-Mondeo` `b274d15e8b7304170a24a84b9b892dddee5cd545`
- `Ford-Mustang` `1cfbab081b012f01538ffb50c67ea169ad282e54`
- `Ford-Mustang-Mach-E` `66e0afd2f6d9315d575c782fe3c007aa96a51d07`
- `Ford-Puma` `eac377d673954d14e57628a362ff2ebca2e1314c`
- `Ford-Ranger` `063f10e028becbf732d57e11d4248c79b5ec9592`
- `Ford-S-Max` `779f52afcfd542b32dd8fbd69d6e44872bd882f5`
- `Ford-Taurus` `ea0c9d13b57a2e5108eb0908545b938b9ccd837d`
- `Ford-Taurus-X` `8232107bf53cf74ea1c8b02730d62a304655e7dc`
- `Ford-Territory` `517d48bf0f85b0c4635ab868babaed87775c0976`
- `Ford-Tourneo` `2948a63a5650aff6f9d31bddf92b291f68f8d51c`
- `Ford-Transit` `0ba70c260dc65aa3cde5e2af1d989b5df00eec32`
- `Ford-Transit-Connect` `ea3841226bedec53b2adc00d80824a446aa50e5c`
- `Ford-Transit-Custom` `3af524b80a8a66caa13ab562d37c6f545efb0c41`
- `Genesis` `aa34f19df1699e17d078cce603650f97f0389ba1`
- `Genesis-G70` `9d44c8f6bb10630d181cca71f576fc403e05635b`
- `Genesis-G80` `4821677f173fad8deeb15effe5d2150f819b18d2`
- `Genesis-GV60` `946c75b19d25a48cc9b8ec668927a4eec0226a52`
- `Genesis-GV80` `c0d6a90080518f6ab2dc3a2db731aa9d3bbad228`
- `Honda` `f263e05234c4d1d4005d0287a251e5eae8eea7e8`
- `Honda-Accord` `56854ed088b68ecb513d1a3a1744901d80470d7d`
- `Honda-Accord-Hybrid` `ffb468457ec3df991a8b59a73177a349a02305a6`
- `Honda-City` `f0a65821bb27e34e97569b9067aa600a17ac8f18`
- `Honda-Civic` `c3afa90e3b289917940016b4a5d59a6ac51b225e`
- `Honda-Clarity` `488651a6fe0dc54a55f735a86df9f80bbfe887ea`
- `Honda-CR-V` `19397777c43932e8fdc2bc2c8e8b87ca59c49dae`
- `Honda-CR-V-Hybrid` `e55d6153f5e999bf245eee5a152cd4bd6ca56069`
- `Honda-CR-Z` `1e2cb1f0c4f1ffd6b9350a5644260abf4f3c00e3`
- `Honda-Crosstour` `366e39acb9990875ab61fad00b0ecaecadf8c1ad`
- `Honda-Element` `154b2eac4a8fbbd6b031d53a55603d86033046b9`
- `Honda-Fit` `e3a4618fd91ad67db7df1cda109ad308872f61c9`
- `Honda-HR-V` `e8855cf30e3637717254ee9c5560e0e448118902`
- `Honda-Insight` `b4bc2b1fff61fad7d45b562fe848e2e6edac3615`
- `Honda-Jazz` `39c10ac11720c1264e1871c1a139ac468c8d6f4d`
- `Honda-Odyssey` `e84843ca47b30fd204eaee0016b1642bb956987a`
- `Honda-Passport` `0a3690eaee5d9b633e3f4014f95562216264b8b2`
- `Honda-Pilot` `26135b68b19256bf0b7d1871a1f802e236bb6f72`
- `Honda-Prelude` `362d5da4126e0ff779a3e93d70763c0fa5aee865`
- `Honda-Prologue` `0ac3a5a4a52b202277188656d420e2a6914aa56c`
- `Honda-Ridgeline` `0f9f0d55a1c43ffd93e840e7fa1855d03a812805`
- `Honda-S2000` `5d66defb80df847a0b55a7e080d63821d415bc8a`
- `Honda-Shuttle` `1171b9c6be401349e61ec0f9325bcab5401eaa75`
- `Honda-ZR-V` `9a591318128aac3b6716bc10f4ae1ae25c9a4152`
- `Hyundai` `bb6ff076c3cc41a73f2518fe4e6c7d65c12cc1e2`
- `Hyundai-Accent` `da3407b07ad9e7f7386373f749619a9f0d5866e6`
- `Hyundai-Avante` `f7ecb4cfe28411a84e4dd4ee0a0db1601508f97b`
- `Hyundai-Azera` `2b372ae721460774217c6ca50895e97b15ba7656`
- `Hyundai-Bayon` `9001865873427938cd4dd5134673f67b28039354`
- `Hyundai-Elantra` `5b71fecfc6408cd4f93d25d7eb9320dc685b9ec9`
- `Hyundai-Genesis` `d417c4bb1163c1d532f4cd820e6a285970ac6622`
- `Hyundai-HB20` `d14bb2ac48ab7be4cc0ce2a5858df2d9a4cd4ce7`
- `Hyundai-HB20S` `16c2e4f3e49fcd4843183fa5c493e03ebe6d129f`
- `Hyundai-i10` `6c30ba02610ab3f79f32e0eab0952af1741ec8a5`
- `Hyundai-i20` `e5be1cc8567d5038d8365aae27aa645985547990`
- `Hyundai-i30` `9b5329cc894cbaa0e015fff6c34914c3e44609f9`
- `Hyundai-i40` `a5b4982fcd0060fc28816190ae058ab7d6229853`
- `Hyundai-IONIQ-5` `53d785a14eebbeed9998a0fee04f7dd639566cef`
- `Hyundai-IONIQ-6` `b489ef9bdfab04705160d7dd8140d07d179285ea`
- `Hyundai-IONIQ-9` `a987c15322063ba500649c1fd8337192c5aa2eec`
- `Hyundai-IONIQ-Electric` `d1727b8a1822a7eff9e686397eb82318b86e9464`
- `Hyundai-IONIQ-Hybrid` `a2f325cc3beb45efab345ecd58fbffc6b5a2b2e6`
- `Hyundai-IONIQ-PlugIn-Hybrid` `1f07a80d01d161e86745d838e3cbcf7b321643cd`
- `Hyundai-Kona` `6ed475a277ecf18ebceefa43755664e2f061d094`
- `Hyundai-Kona-Electric` `da9a5461504c1a7bf5ca265ed7aabc65eedba241`
- `Hyundai-Palisade` `ae82fc9058eb874610a064ca6ced7ea6cf99cffd`
- `Hyundai-Santa-Cruz` `9f7bb4587376e5986a659549dbbc25c3c3503efe`
- `Hyundai-Santa-Fe` `1c6571782dc4e41e13cb286d7c8394ae6b98ebf3`
- `Hyundai-Santa-Fe-Hybrid` `c833e6b06fba7ff3f620138610b5280f3b66a78a`
- `Hyundai-Sonata` `08a72081583058c4bea070fa7e65c4ed169c01b4`
- `Hyundai-Staria` `e1a165af71bb28f696dac7cc2a6b7924b5518374`
- `Hyundai-Tucson` `b04b494b7d9ec7eaee5b4ca5ebc441524700d57d`
- `Hyundai-Tucson-Hybrid` `64c05572ca032f60e653ad73667649b690858973`
- `Hyundai-Veloster` `2281c26175009549a39e1fa98c1939b88c0420c0`
- `Hyundai-Venue` `1a852a10ce6b3cf8e1b4060ecc3c06c1201b0432`
- `Hyundai-Veracruz` `9130ac41db68fab9de533deaf101bbe94ed9bcb4`
- `Hyundai-Verna` `d223b9602c64c033f150486621b5b0c2a4523e2d`
- `Jeep` `ca3f8b2eca05e703fd99dc900c33ab69f8d6810a`
- `Jeep-Avenger` `79d463d67dcff5a47756cea12f0c9b26c3565510`
- `Jeep-Cherokee` `b4b0b3cb18c37606801493dd297c5eac23392c15`
- `Jeep-Compass` `9e73b61d07fb94dc88352badc55f6cf9e8aca99b`
- `Jeep-Gladiator` `1534005224d60a0e6cc161d550bbd1087cd15808`
- `Jeep-Grand-Cherokee` `146214098d4d2aae1baf7e511b15a3136a0f3efc`
- `Jeep-Grand-Wagoneer` `2ff2e051f3014a21926fabbb6fbd8b3264cd9b04`
- `Jeep-Patriot` `e2dba5d8b3265a95fb6e582375118927b4628367`
- `Jeep-Renegade` `7ac8fbd3119a28d8390aabdb13dfb1e9247380a9`
- `Jeep-Wagoneer-L` `c9d8489aec2255553bfc33168c2b9425d095fb81`
- `Jeep-Wrangler` `292733c9550245227c132b8925fa21929d80a1a7`
- `Jeep-Wrangler-4xe` `17a638cd64e8a26c458e4f7d8a6e2c2955d3c609`
- `Jeep-Wrangler-JK` `5fdf8a99b49f691271201253f02312fbb61020ac`
- `Kia` `d7791fad80563a599cdccdfebba405c8079f812c`
- `Kia-Cadenza` `daf301cc1cbe34debc0a2e8de4a9d995f97d250f`
- `Kia-Carens` `515fcdebc39c3f9b8d45fa4b6e49545142ada140`
- `Kia-Carnival` `da7efc61a6f71c0f0dc3603f381552dac0416c4d`
- `Kia-Ceed` `097495edd236ce749eeddff81688696e98a70f93`
- `Kia-Cerato` `c8da729eae23ba44c1d359c681747a76f7199314`
- `Kia-EV3` `efef7fe72d76b9833a8dde78f8b02d75e5efe1a2`
- `Kia-EV6` `eb86b39748466cf87427e90677b2ad95f7ded0e1`
- `Kia-EV9` `1f359d1c2f0252ddf351e0b6776be6437c69942d`
- `Kia-Forte` `fd4c9f7e4f4ff722073e3863721f6b17fb7a129e`
- `Kia-K4` `5111e5fa5c20ffa32d9060bafeb7c92b28df295f`
- `Kia-K5` `e38caf717496c0fd085e90394b6acbef49e625ff`
- `Kia-Niro` `baf37a9ef740398191366149ad428cb35a0ea92e`
- `Kia-Niro-EV` `030fb801f9f733452bae9f8052086773625b6467`
- `Kia-Optima` `e51386a7ae2db37bbc3ba81f42392a028355bf19`
- `Kia-Picanto` `0700bc0ba9cda922c09877e453de7d4db05f03dc`
- `Kia-Rio` `db278cb909273dbe20de449c90e82fe141ba9bab`
- `Kia-Seltos` `293a29f80823453bb610736f2bb90826a3bb6407`
- `Kia-Sonet` `0fb68dee3736a09167d1b317fc760df1514caa30`
- `Kia-Sorento` `73982f09d6b05d7bf852a36d88d025ce7a71b9b2`
- `Kia-Soul` `003b01a338fb29cfc176f361260a0ebeba480d2d`
- `Kia-Soul-EV` `d864937e03bbfe7fe2c03e534730596858928592`
- `Kia-Sportage` `33c9908bc876ff57ad372164f6eb0adadc3870e6`
- `Kia-Sportage-HEV` `e2f6d4c755e87ed670b82d72b608e81756e57001`
- `Kia-Sportage-PHEV` `dd4e2848e5537f03149ba3045776e46d09934121`
- `Kia-Stinger` `d68f2df9e49c82b67e9799569382af12228d9614`
- `Kia-Stonic` `4ee18768cfe67997fb41259bf968ab330a589223`
- `Kia-Tasman` `14830e5b34c0ebaa902bc804425be35d0649138a`
- `Kia-Telluride` `56fd2ecf6bc60155adf664be16639116f4d9cd11`
- `Kia-XCeed` `12f749d1880a30ee2f91a9a2f77210ef87abf5ec`
- `Lexus` `81f9222685cee39587e5596a5d05f88b50eca079`
- `Lexus-CT-200h` `a5037d5d3ee68f1bc42ce3f279bd23ee01b4520f`
- `Lexus-ES` `844951dec1a9db71fa4e67c9cee91ae6368deca2`
- `Lexus-ES-300h` `ac03dfc8f5f363c4feea2b2169e7abb1deee6702`
- `Lexus-GS-350` `d1d61d057858f190848b1bdbb32bf742705706cb`
- `Lexus-GX` `7d89d09bad8ea7c752a7a8160262141a7b12b46f`
- `Lexus-GX-460` `87fb11bc9a1a114c5e4b454b48a1b25900456ed4`
- `Lexus-GX-470` `ff7ae61ff65ca487ff1a227df25ba581f9f91d12`
- `Lexus-IS` `777e445ed619524108e270488fcb82d78db9938f`
- `Lexus-LS` `243c340bd36ffd3dff21b874081fcb873e652996`
- `Lexus-LS-600h-L` `3ae26b579108e94e1d05f0cd9416810685755f0c`
- `Lexus-NX` `a144983416fc34f293eca30a3637d44ac5242386`
- `Lexus-NX-350h` `554605852d37f1fd0a8c6536fcb185950fe8c731`
- `Lexus-RC` `e3f8e4e368e3512f5ec5ac335b42336676dd6340`
- `Lexus-RX` `699927b8f096974964c717aebc5c58e5042b42d6`
- `Lexus-RZ-450e` `d5e997167e04b09f286dfd5cddf6cc639e817428`
- `Lexus-UX` `d01010f5d1df676cacc4025cb2c8dd2f30fc5784`
- `Mercedes-Benz` `2447bb5be4f855cac9a5f534260c2cd3f308f1af`
- `Mercedes-Benz-A-180` `266413fb47cffc90a214d4774be9a6e0b2acd225`
- `Mercedes-Benz-A-200` `cae448d6615af2f6bfe9a4d168b5acbb1e00b19c`
- `Mercedes-Benz-AMG-A-45` `84e2c315c05415d3c486cd35b5240ec402ab54f2`
- `Mercedes-Benz-B-Class` `1aaebc25892ff7f3e573fc62b0cd8bd597ef3b55`
- `Mercedes-Benz-C-Class` `6b67964624ec0c8d57d678b359555d0455039d06`
- `Mercedes-Benz-CL-Class` `503b5a2b5487fa2c7c396d68b00e59fd2e96d822`
- `Mercedes-Benz-CLA-200` `4ad89df7749bcbd5c6ae2c83959562929572eac0`
- `Mercedes-Benz-CLK-Class` `61e715fb933db5a2ad1f8ca15751ed167442589b`
- `Mercedes-Benz-E-Class` `15f06ba44b6e2fabe3308be690097dc5cf85013a`
- `Mercedes-Benz-EQA` `54d7d017d00e30f977a9cf8a79498c9906963209`
- `Mercedes-Benz-EQB` `58c0639f6c2f09f415e0f10f1a167bab154ff747`
- `Mercedes-Benz-EQV` `9f7ebf2d6871737d57acda696aee15707bb085aa`
- `Mercedes-Benz-G-Class` `5a011450343e0001946de8baced820b390edcce0`
- `Mercedes-Benz-GLA-Class` `8702f7d4a4271ffc1e5d6eed9385ff5dae0709ae`
- `Mercedes-Benz-GLB-250` `6b9ca60291156dfd48e35c19fa27483742701cf5`
- `Mercedes-Benz-GLC-Class` `8bb1a43da948fd35c3fe924b26d27e2d12586bc1`
- `Mercedes-Benz-GLE-Class` `6b93cb06813ac0ef747a5d092c77103b9b415459`
- `Mercedes-Benz-GLK-Class` `df539c72bc8c9ba33a2d65a167eab7e8b6a63026`
- `Mercedes-Benz-M-Class` `31c9e82d04634e30c55096f42672ccde510ac4d6`
- `Mercedes-Benz-ML-350` `a2eae052e4df589aee3ed50fd125aa8c3ff4d86b`
- `Mercedes-Benz-S-Class` `98a34d86a6ea58afc7224f608d0e26681d1a854d`
- `Mercedes-Benz-SL-Class` `d55e58e4742bc6209aafbd3d29030a45276886ff`
- `Mercedes-Benz-SLC-Class` `0f8461348970dc5e9a712216b020c6987ab2d4b1`
- `Mercedes-Benz-SLK-Class` `87717d0b8f544c7ea4004238c2c5ecfa7d7035af`
- `Mercedes-Benz-Viano` `fdb0806430c8b2576159ee53dd5c9a52d84616ad`
- `MINI` `83c0d696c36cba5ef3a2e04b3ffc4a7d42ddda53`
- `MINI-Clubman` `f4927da60a9b51317334d4cd337c7568cd63bedd`
- `MINI-Cooper` `ec14e1202ddb44b0864ae9b0f475ef6ae7ab172b`
- `MINI-Cooper-SE` `7ffbff125e32601669eb192e136aaa68e1091ac5`
- `MINI-Countryman` `07ddd3ca873a5188c067bc8f4b652e1e586dcdbc`
- `MINI-Hardtop` `540b9c5842933a3bff232ebbe6928b6caf212f81`
- `Nissan` `a942123c9a1fed49800274de37cb2fb658786668`
- `Nissan-350Z` `46ee35fc66f715b00193e17f35facf309b8d8479`
- `Nissan-370Z` `962cfe5056b6f8e8daaafaae91319199fb592f90`
- `Nissan-Altima` `fa282cb940185b1c85a4a62e063fdc7efe43afaa`
- `Nissan-ARIYA` `d2f061b882adae1e734566c517b47b9a3c86db39`
- `Nissan-Armada` `5b8dc4d33bb613b8543406e75ce465658c19057b`
- `Nissan-Frontier` `699129cb6f752e99cd1d598bc40469aba391476d`
- `Nissan-Juke` `0ed71a8c400b0c35b1c91d960efd393165bb50e4`
- `Nissan-Kicks` `0105827e6b40fe0fb70d951b4f213b40dad58a71`
- `Nissan-Leaf` `5d9084f2907a6d7b11930c446482555feb48a4e7`
- `Nissan-Maxima` `4514c73c031d8b886bf50b20bdbe712f77912c01`
- `Nissan-Micra` `4c4991a5b1293b32bb6a9a487a87494ef7d5d7e9`
- `Nissan-Murano` `cbae839e30f4bce2918fece11aadc804f6df6505`
- `Nissan-Navara` `96ab5996588597f88f22d33e483a1cf9955d2ef4`
- `Nissan-NV-Passenger` `ef60369bef151107232e510984abba56921a6150`
- `Nissan-NV200` `d84e123c9755067dc84ed6f3db93b9dcb1512216`
- `Nissan-Pathfinder` `3f021f113182ba5ae1bdc1628d0fcd5b63cc9f97`
- `Nissan-Patrol` `9dec6c70dd51f7fcb4cc39254d01216886034ffa`
- `Nissan-Pulsar` `ba242e381856e1c2f71570f4453cce85138900dd`
- `Nissan-Qashqai` `9e1e7616680c5233067c460c101d04e9f745460c`
- `Nissan-Rogue` `b3d52b34a7d70fc2c9b12f31b8068198af84644c`
- `Nissan-Rogue-Sport` `e7e4cfb3e5a87c262f50e2c8ba6cd23cdbbcc57a`
- `Nissan-Sentra` `a5360e38fc3c60428d0a3332ec523dd63277a1f9`
- `Nissan-Titan` `d3cdc6005d6a176574f51fe49ed662c8aa594b4d`
- `Nissan-Titan-XD` `cfe012783959663ac2380d8a978913059d4d9978`
- `Nissan-Versa` `6de1a0d3ed42b94d56f64178b8939d29549346ae`
- `Nissan-X-Trail` `3687bf52253f0451cd10dadde838110e8ef12a25`
- `Nissan-Xterra` `f1121f329fe3ae3f61cf4d08bd5dca6ca5cc6638`
- `Nissan-Z` `b43d0ae94d3cab8a7c1b09905534b476e410f398`
- `Peugeot` `2a3c153c442a699cd3e7ae1763454f14c563170b`
- `Peugeot-107` `9fcb24cdc41b2e0d7fe5c9a721d0cb5a64b9ffc9`
- `Peugeot-2008` `140a5516c663a55cb3faa8ff366e332f58dde7f2`
- `Peugeot-207` `e6a19c85fe9458e6cedb27d0e1e0765d010ed0d4`
- `Peugeot-208` `3413cc263c83510640f5849572a201e715a45944`
- `Peugeot-3008` `f464c1ee91a941057d69e1530880008d48bbf411`
- `Peugeot-308` `0a638950de62f5ba15f94212cd59cae3d4911bd6`
- `Peugeot-408` `9c77cd84f99f5e6a6f32573ecda9ddc12b871eec`
- `Peugeot-5008` `560a4b3f20c8d33c1177320bb4548df9ba3788ef`
- `Peugeot-508` `f785b853d07e531324e4b5fd0af1a07b60ae7b69`
- `Peugeot-e-208` `ae6510675a7527a13327bbf3919b7c6393c56cfb`
- `Peugeot-Partner` `f9fa5dd25c3f585bac9d54059bc7fdb49ceb919e`
- `Peugeot-RCZ` `a4ae26489b80a4df832f3fbec25c7a81b7493599`
- `Renault` `219a4f5de4a5cea7bbc5dd6a99bf144a657716fb`
- `Renault-Captur` `de08c2580a66ee15919cdb296432051d80cbc3b2`
- `Renault-Clio` `9f75f9aa1f069038fbc706860e7c693338c5e33e`
- `Renault-Duster` `e016ff98bc3435030082a5197d80d276999dc3d5`
- `Renault-Kadjar` `e428494b38636526a040e45901ec0a43635301f8`
- `Renault-Laguna` `1edb60d83fe31e90f2eefce5e9cbce906563796b`
- `Renault-Megane` `ec48d3c80c18afb66d0341768fc46e7f1f7b8de8`
- `Renault-Megane-E-Tech` `e23c0adbe25fec1d8ead29ff99962e0f793a4005`
- `Renault-R-5-E-Tech` `50af9ce28a7e15bb9fa9eb48015a6c437549dda6`
- `Renault-Scenic` `a80b7297f06597cc0b040bddccc99a704e07ae7c`
- `Renault-Symbioz` `17fd67b6ae405f842d02a1bc89b81b8ad8599970`
- `Renault-Trafic` `3c878ad8858c6d11422a5f1d102aa36516d47b90`
- `Renault-Twingo` `93938c73acdf09b66fc127bc75ea55c837f29224`
- `Renault-ZOE` `d1249b3e9af19cece30ced9eba638bef530cd706`
- `SEAT` `dc99b34ffad3bca65f887b09813313b3b1739a67`
- `Seat-Alhambra` `54636c63dcd52ec132ebff76312060d3d0326053`
- `Seat-Arona` `9a219b3221991e1eea054111b5bb2e131bfd5345`
- `Seat-Ateca` `a4944d88c4a5733025e03fc9b77a184ba15383ea`
- `Seat-Ibiza` `043fb69654927bb965d01af67d0d6b9e3a9a819e`
- `Seat-Leon` `05357ccf98ef4da256e81c643946e10e7dea3f90`
- `Seat-Mii` `2f3a780ade193580e0eb1b49b0a2f7778acba9d6`
- `Seat-Mii-Electric` `30a6b97520bd4eedbea837f6e41a1526e358b957`
- `Seat-Tarraco` `15799fe7bdbf3283ac3b6699b13f60f6c62d49fb`
- `Skoda` `669c406646889341cb4b0d9cfd5585e28ac81fa8`
- `Skoda-Citigo-e-iV` `f4e9fbdcf5bd1997805adbf076dfb682a6fb5086`
- `Skoda-Enyaq` `cef2788bc18a03ed1e19fa2c9486522b8835028d`
- `Skoda-Karoq` `1f72fc410b3d69c5688ce550f04a60e26ad243b0`
- `Skoda-Octavia` `624e62f8a219c4f2b1949c628482064d7cdaa53d`
- `smart` `69085610192fd8c21c15979040d83a24862b6284`
- `smart-fortwo` `ac808a32d526f624deb1521ca92bced6e6e3e9c3`
- `Toyota` `4a9743a50948c3ad49887a5a53ee0832db75bf75`
- `Toyota-4Runner` `883ecc1fcec02f03ae4f350b8acd457c4c1de611`
- `Toyota-Allion` `74038b96c1b85225a68af6729e9547695a6e87c2`
- `Toyota-Aqua` `09f57c30055a0e8265c4a4087a9c3b9989763432`
- `Toyota-Auris` `326e5223b6746b3fc7c3f8a14b551842d34b3c7d`
- `Toyota-Avalon` `9637723b9340661a3c0f72d6a081abef39b0e809`
- `Toyota-Avalon-Hybrid` `248526d18b953676ab7dc78ced7c6c2f9e22d18e`
- `Toyota-Aygo` `101a5f3624dd4df145bc60f53dc3bbedd24a8080`
- `Toyota-bZ4X` `7370cda7995fe769ee52ff4ee8b92246b25e98b1`
- `Toyota-C-HR` `efd74cb753a10b2d08baf3e908763dfd738f7302`
- `Toyota-Camry` `f1d7781ed2584111bd9a5af733e3bf1bee8c9aee`
- `Toyota-Camry-Hybrid` `4846dc7f0d6026ba7883cfb917de845f93e90243`
- `Toyota-Corolla` `db4a85f26d9186b2f113c81efc38e9f8a9a65cb5`
- `Toyota-Corolla-Cross` `d10e9bc03d4521867dd16e8ccbd97ab421c1331f`
- `Toyota-Corolla-Hybrid` `a707b9de1a6fd1c55fe91f55cbd9cb50499caef9`
- `Toyota-Crown` `bac4d5f4bed99de78700480f3ec5016ca901b6e2`
- `Toyota-FJ-Cruiser` `a016eabb0045265bfb20882469c813a8febfcbe0`
- `Toyota-Fortuner` `0926135bf75ec7a3c9aac95ae7df6cfa960076eb`
- `Toyota-GR-Corolla` `8361474d78069f28ea65103180f69417e0b87525`
- `Toyota-GR-Supra` `b9e2994d1aae6f80b30a95899d97c21e214be7ef`
- `Toyota-GR-Yaris` `7d9501d32f3ab706b829aabfe3413fbe967711e7`
- `Toyota-GR86` `70e6a932b61a60b0451bbdb55b7b94b82a357d79`
- `Toyota-Grand-Highlander` `6e951a97d0a21a87716283abca641451a3bc94fa`
- `Toyota-Grand-Highlander-Hybrid` `d337a702be9a92760eb61495da37d2790bfd4a0a`
- `Toyota-GT86` `d529f98c937d06177f4cf0b4416a917319ab385a`
- `Toyota-Hiace` `400229849a00e39ee875ced057912e17e09a9df4`
- `Toyota-Highlander` `53b2daf771eef55d611d6302e81bd5c3385ba3fa`
- `Toyota-Hilux` `2f57650507235f79fa89ea1759c3a64ecabe33ad`
- `Toyota-Land-Cruiser` `caf76e75d3a6b91f773d17a905219a61e97ed499`
- `Toyota-Land-Cruiser-Hybrid` `2b53e87e61f604728d13a0ed7e133b36a7dc5b69`
- `Toyota-Matrix` `489cf2c9d5723cd9bd877747b9b0a8732e5fe4f5`
- `Toyota-Mirai` `566bc8957b09ed2ab5e1b87cb4178ca8af9ec225`
- `Toyota-Prius` `a3ae455fd4c41619c0d802f815bed15dd1d755b2`
- `Toyota-Prius-Prime` `e721d330389471bcbba8ffba363a654b41bc4719`
- `Toyota-Prius-v` `c74e680beda343a2e98b948afb113a39caf8a41d`
- `Toyota-RAV4` `76220484f241217e68f74bfc16da86bed20e195c`
- `Toyota-RAV4-Hybrid` `3e47e87eafb499002ec816126b7f20e90da5002c`
- `Toyota-RAV4-Prime` `450e48714e5dc258a6dc79df67541502920fe48c`
- `Toyota-Sequoia` `33ba8381921359567e294d6cddd8ac374c9c0c24`
- `Toyota-Sienna` `3651fe90a89bcfbdf3c33bc9021efd9d583a8543`
- `Toyota-Sienna-Hybrid` `a3697a30ff76472e7e35d8585ea543aaebceee04`
- `Toyota-Tacoma` `2d14ec48be32e162a114b0f5ca4e94d2bb2b07cd`
- `Toyota-Tundra` `7e2e718449533cd7d9a3e8945368647d763701f8`
- `Toyota-Veloz` `00b48bf78ce5c38de343d8aee140b05dd6bb0ff5`
- `Toyota-Venza` `1bcefe642bacbfd06d15fe87915bbe6e8b3a2d4d`
- `Toyota-Venza-Hybrid` `95d32c42f55b20b17c4b852e3c084fa8d348137c`
- `Toyota-Vios` `95f37e524d6c6b317619b2fe84646459e95860a5`
- `Toyota-Yaris` `895c1004981551633ed79a7939746108de558e12`
- `Toyota-Yaris-Cross` `a0013b49704f08419de834a439c65028f13f97e9`
- `Toyota-Yaris-iA` `78585d7e1a2a5bc351beeb36a487fd9eeed00d4f`
- `VauxhallOpel` `051188941ee09847b1f6992aa0f8deae3f245d76`
- `VauxhallOpel-Corsa-e` `a62eca7ef18cbb4d7e8dd9f2fa3bf0f1f8adc6bb`
- `VauxhallOpel-Mokka` `9bcbb1a40b1811a350da890e3390ac669fab21ac`
- `Volkswagen` `95e671f0db45ac3973fe5e44e0685e0fc475cf19`
- `Volkswagen-Amarok` `2e357ca0c86b4cf7294530031a47b04eeb9e7dcb`
- `Volkswagen-Arteon` `ce9287ceb74252af722b9872a5b74ee54c3e10b9`
- `Volkswagen-Atlas` `9fee00e3e10ff1e40979fbc747671cd44b47491e`
- `Volkswagen-Beetle` `7eb0594db82d4af79d3f4c6b9984cc9e7ae6c1cd`
- `Volkswagen-Beetle-Convertible` `19b419acdc4cd2e532df3df0d588144728b801fb`
- `Volkswagen-Caddy` `694f14c05dac1dab627c8f7c91dc002cf5c3f011`
- `Volkswagen-CC` `fd55fc891c40dbc6074b82b34d13aa7b878e54de`
- `Volkswagen-Crafter` `d45d9ef275979def3789a91fc5eae31861685516`
- `Volkswagen-e-Golf` `ee6a629035f8d77530e718e41aa299f1d3c16d04`
- `Volkswagen-e-Up` `88773cfcd0daa6a1a315764f31d1a862d389e972`
- `Volkswagen-Golf` `3697a5714d2174463ac914d33f631e9773190e53`
- `Volkswagen-ID-Buzz` `24feac78145866a054c8eac5f338abc0534e3d04`
- `Volkswagen-ID.4` `a36a9ac5b61b71a56039fb5729e3c94c576e0b2e`
- `Volkswagen-ID3` `1ce5db1cd2f1df220172b10e32c1fcef1b2dc893`
- `Volkswagen-ID5` `32f1b641b2c62151fcff61213e8da7a655b6872d`
- `Volkswagen-ID7-Tourer` `787ab182ac21fcc062e3c2324453065b4b98bd39`
- `Volkswagen-Jetta` `978bada2a383b6859143262407e1a442866252f5`
- `Volkswagen-Jetta-GLI` `bae68f6595ca0be307966e330315b459c312712b`
- `Volkswagen-Multivan` `f8efb71b54aa1249d4ade2f4bdf562149aaabb86`
- `Volkswagen-Nivus` `9ae52b3ac2b2d3e5ee3c89158bbcb5dca2cecac3`
- `Volkswagen-Passat` `3b56a1b2e7c832f5dc99626d16a6fde70631b22a`
- `Volkswagen-Polo` `3375c8ab4f9aaab0f9578af9b81a0c89f356bb35`
- `Volkswagen-Scirocco` `7d32a5c38868184693dcf94bc77b235f503d306e`
- `Volkswagen-Sharan` `e48e4908b32c4b37e25348ca4285839c01f89c71`
- `Volkswagen-T-Cross` `c60a236752b9ae697e5143765d4843a44ce2c092`
- `Volkswagen-T-Roc` `033893a68aab4dd8b9de7d6369fff3c1a00244e1`
- `Volkswagen-T6-Transporter` `b08d1aff95542905500297ba177b9279e0498d30`
- `Volkswagen-Taigo` `0f3775220eabba5f0247e49c545f0a89ca2deadb`
- `Volkswagen-Taos` `b90deb94321c80149efee68473905eb023023208`
- `Volkswagen-Tayron` `04bc75e7fbda83ade68404c8d9dbf463acb587c5`
- `Volkswagen-Tiguan` `a0ff41b301a7545ff660bea097835af415fef3a4`
- `Volkswagen-Touareg` `5dd424675451b1009e39b0044b5acd7e6439aa39`
- `Volkswagen-Touran` `d399a29b8e51b68b501869e2fb8004a52cc1235e`
- `Volkswagen-Transporter` `c8c18f2be1b395446e40fedfb864fb830a0a1b9c`
- `Volkswagen-Up` `b17f25ce177ba5564536c881080a93dfb303b1ce`
- `Volkswagen-Virtus` `aba07f603fe1fbb3d54312d0da5df38cb18af4c7`
