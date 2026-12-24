<!-- description: Ask for a token before somebody creates a Circle, and hand out enrollment tokens. -->
# Client admission

Without this option anybody who reaches the server can create a Circle. With it, a client first gets a token and spends it on the first request for a new Circle. The server cannot link the token it accepts to the token it issued. The rules are in [CP-CA-001](https://github.com/ThorFuchs/CirclePost-Spec/blob/main/spec/profiles/CP-CA-001-client-admission.md), an optional profile that is still a candidate. Its test cases are NOT_RUN.

## Make a key and an enrollment token

The key signs the tokens. The enrollment token is a secret you give to a person or an app, so that it may ask for tokens. The server only knows its SHA-256.

<!-- run: in ~/circlepost-admission -->
```bash
openssl genpkey -quiet -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out issuer.pem
openssl rand 32 > enrollment-token
base64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
cat > admission.json <<EOF
{"required":["provision"],"attesters":["enrollment-token"],
 "issuerKeys":[{"privateKey":"issuer.pem","notAfter":1893456000}],
 "issuance":{"maxTokensPerRequest":8,"tokensPerCredentialPerDay":20,"requestsPerMinute":600},
 "newCirclesPerHour":1000,
 "enrollmentTokens":[{"sha256":"$(openssl dgst -sha256 -binary enrollment-token | base64url)",
                      "expiresAt":1893456000,"revoked":false}]}
EOF
ls
```

```text
admission.json
enrollment-token
issuer.pem
```

## Start the server with it

<!-- run: background until "listen" -->
```bash
server/.build/debug/circle-provider \
  --capabilities vendor/circlepost-spec/capabilities-core.json \
  --port 8080 --admission ~/circlepost-admission/admission.json
```

```text
{"kind":"circlepost-s04-local-provider",…}
```

The server now says that it wants a token, and for what:

```bash
curl -s http://127.0.0.1:8080/v1/capabilities | jq '.clientAdmission | {profile, required, attesters}'
```

```text
{
  "profile": "circlepost-client-admission-v1",
  "required": [
    "provision"
  ],
  "attesters": [
    "enrollment-token"
  ]
}
```

<!-- run: stop -->
```text
{"kind":"request","method":"GET","target":"/v1/capabilities","status":200}
```

## The fields

| Field | Meaning |
|---|---|
| `required` | `["provision"]`, or `["provision","activation"]` to ask each member for a token when they join |
| `attesters` | Only `enrollment-token` works here. App Attest and the Android attesters are not implemented, and a file that names them is refused |
| `issuerKeys` | RSA keys with 2048 bits as PKCS#8 PEM files, relative to this file, and the second in which each one ends |
| `issuance` | Tokens for one request, tokens a day for one enrollment token, and requests a minute for the whole server |
| `newCirclesPerHour` | How many Circles may be created in an hour |
| `enrollmentTokens` | The SHA-256 of each token in base64url, when it ends, and whether it is revoked |

The [Node harness of CirclePost-Cloudflare](https://github.com/ThorFuchs/CirclePost-Cloudflare/blob/main/local-provider/README.md) reads the same file.
