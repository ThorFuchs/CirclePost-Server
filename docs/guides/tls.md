<!-- description: Let phones and other computers in your network reach the server over HTTPS. -->
# TLS on the local network

Other devices reach the server over HTTPS. A script makes a private certificate authority (CA) and a certificate for your computer. This has not been tried with a real phone yet.

You need OpenSSL 3 or 4. The one that comes with macOS is too old: install it with `brew install openssl`, and if the script still finds the old one, set `OPENSSL="$(brew --prefix openssl)/bin/openssl"`.

## Make the certificate

Name the computer as the devices see it, on a Mac for example `my-mac.local`. This page uses `localhost`, so that you can try it on one computer.

```bash
scripts/local-ca.sh ~/circlepost-ca localhost
```

```text
CA for the devices: …/circlepost-ca/ca.pem
Server:             …/circlepost-ca/server.pem, …/circlepost-ca/server-key.pem
```

The CA can only issue certificates for the names you gave and their subdomains. Keep `ca-key.pem` private all the same, and keep the directory outside any repository.

## Start the server with it

The origin has to be the address the devices use, with the port. For other devices, also add `--host 0.0.0.0`.

<!-- run: background until "listen" -->
```bash
server/.build/debug/circle-provider \
  --capabilities vendor/circlepost-spec/capabilities-core.json \
  --port 8443 --origin https://localhost:8443 \
  --tls-certificate ~/circlepost-ca/server.pem \
  --tls-key ~/circlepost-ca/server-key.pem
```

```text
{"kind":"circlepost-s04-local-provider","origin":"https://localhost:8443","listen":"https://127.0.0.1:8443","dir":"…","conformance":"NOT_RUN","deployment":"NONE","implementation":"swift"}
```

## Check it

curl accepts the certificate only because you name the CA:

```bash
curl -s --cacert ~/circlepost-ca/ca.pem https://localhost:8443/v1/capabilities | jq -r .version
```

```text
0.1.0-draft.23
```

<!-- run: stop -->
```text
{"kind":"request","method":"GET","target":"/v1/capabilities","status":200}
```

## Trust it on the devices

Copy `ca.pem` to each device, install it there and mark it as trusted. On an iPhone that takes two steps: install the profile, then switch on full trust under General, About, Certificate Trust Settings. Remove it when you are done.

The server certificate is valid for 397 days. Run the script again with the same directory and names to renew it; the devices keep trusting the same CA.
