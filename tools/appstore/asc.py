# Thin App Store Connect API client. Reads the private key straight from disk and never prints it.
import json, os, sys, time, urllib.request, urllib.error
import jwt

KEY_ID = "VUMFH58NH8"
ISSUER = "b5d76b59-7485-4139-81b3-52350bd920fd"
BUNDLE = "com.tahacaliskan.automulti"
BASE = "https://api.appstoreconnect.apple.com"
_key = open(os.path.expanduser(f"~/.appstoreconnect/private_keys/AuthKey_{KEY_ID}.p8")).read()
TOKEN = jwt.encode({"iss": ISSUER, "exp": int(time.time()) + 1200, "aud": "appstoreconnect-v1"},
                   _key, algorithm="ES256", headers={"kid": KEY_ID, "typ": "JWT"})

def call(method, path, body=None):
    url = path if path.startswith("http") else BASE + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": f"Bearer {TOKEN}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        # Keep the body on the exception: it is read once, and callers need it to correct a request.
        e.body = e.read().decode()
        print(f"!! {method} {path} -> {e.code}\n{e.body[:600]}", file=sys.stderr)
        raise

def app_id():
    return call("GET", f"/v1/apps?filter[bundleId]={BUNDLE}")["data"][0]["id"]
