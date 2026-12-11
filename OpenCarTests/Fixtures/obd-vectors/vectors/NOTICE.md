# Golden vectors adapted from OBDb (CC-BY-SA-4.0)

The vector files below hold CAN frames recorded by OBDb contributors (the `tests/test_cases/**` files of the OBDb
repositories, https://github.com/OBDb), converted for the share-alike brand files they test. They are adapted
from OBDb and are themselves licensed under the Creative Commons Attribution-ShareAlike 4.0 International licence
(https://creativecommons.org/licenses/by-sa/4.0/). Changes made: the raw frames were reassembled into one
response, expected values were recomputed exactly from OBDb's decoding rule, signal ids were replaced by this
package's field keys. Full attribution, the list of OBDb repositories
with commits and the statement of changes: `brands/NOTICE.md`. All other files in this directory are not
CC-BY-SA.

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
