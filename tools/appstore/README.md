# Filling the App Store listing from here

The listing is not hand-typed into App Store Connect. These scripts send it, so the text that ships is
the text in this repository and the two cannot drift.

| Script | What it does |
|---|---|
| `asc.py` | The API client. Signs a token with the private key and nothing else. |
| `texts.py` | Every piece of copy: subtitles, descriptions, keywords, promotional text, review notes. **Edit this, not App Store Connect.** |
| `listing.py` | Sends all of `texts.py`, plus categories, content rights, age rating and the two URLs. Safe to run again; it patches what is there. |
| `screenshots.py` | Uploads `docs/store/screenshots/<language>/dark`. Replaces the existing set each run. |
| `pricing.py` | Chooses the price tier: free, base territory USA. A price schedule existing is not the same as a tier being chosen. |
| `review.py` | App Review contact and notes. Takes the phone from `REVIEW_PHONE` so it stays out of the repository. |
| `ready.py` | Reads only. Walks everything a version needs and prints what is missing. |

```bash
cd tools/appstore
uv run --with "pyjwt[crypto]" python listing.py
uv run --with "pyjwt[crypto]" python screenshots.py
REVIEW_PHONE='+90…' uv run --with "pyjwt[crypto]" python review.py
uv run --with "pyjwt[crypto]" python ready.py
```

## What these cannot do

- **App Privacy** — the "Data Not Collected" questionnaire has no endpoint on this API. It is answered
  in the browser, at `appstoreconnect.apple.com/apps/<id>/distribution/privacy`.
- **Submitting** — on purpose. The scripts prepare the version; a person presses the button.
- **The contact phone** — App Store Connect does not return the account's phone number, so it has to
  be supplied.

## Keys

The private key is read from `~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8` and is never printed
or copied. The key ID and issuer ID in `asc.py` are identifiers, not secrets. The `.p8` file itself must
never enter this repository.

## The rule the copy has to keep

The listing may only claim what the build does. `Features.faultCodes` is `false`, so nothing in
`texts.py` may mention reading fault codes — a feature a reviewer cannot find is a rejection under
guideline 2.3.1. When that flag changes, the copy changes in the same commit.
