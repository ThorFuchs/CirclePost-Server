<!-- description: Run the server in a container behind HTTPS, so that other developers can reach it. -->
# Run it in a container

You run the server on a computer that others can reach, with Docker. [Caddy](https://caddyserver.com) stands in front of it and gets the HTTPS certificate. Each person needs an access token to create a Circle.

**This is a preview for developers.** Nobody has reviewed its security independently. Use it with test messages, not for conversations that have to stay private.

You need Docker with Compose, OpenSSL 3 or 4 and jq. For a public address you also need a name such as `delivery.example` that points to the computer, and the ports 80 and 443 open to it.

## Get the files

The repository has the files that set up a server. Docker loads the image of the [latest version](https://github.com/ThorFuchs/CirclePost-Server/releases) when you start it, for x86 and ARM.

<!-- run: not here, scripts/container-check.sh does it with the image -->
```bash
git clone https://github.com/ThorFuchs/CirclePost-Server.git
cd CirclePost-Server
```

To use an image of your own, build it with `docker build -t circlepost-server .` and set `CIRCLEPOST_IMAGE=circlepost-server` for the `init` below.

## Set up the server

Choose the name with care. Clients sign every request for this address, so a server cannot move to another name later.

<!-- run: not here, scripts/container-check.sh does it with the image -->
```bash
deploy/circlepost.sh init ~/circlepost delivery.example
deploy/circlepost.sh token ~/circlepost anna
```

The first command makes the directory of the server, with a key that signs admission tokens. The second makes a secret for one person and prints the file that holds it. Give it to that person over a channel you trust. It ends after 90 days.

To try it on one computer, use `localhost` as the name. Caddy then uses a private certificate authority of its own.

## Start it

<!-- run: not here, scripts/container-check.sh does it with the image -->
```bash
cd ~/circlepost
docker compose up -d
curl -s https://delivery.example/v1/capabilities | jq .version
```

With `localhost`, curl and the clients have to trust the private authority first:

<!-- run: not here, scripts/container-check.sh does it with the image -->
```bash
docker compose cp https:/data/caddy/pki/authorities/local/root.crt ca.pem
curl -s --cacert ca.pem https://localhost/v1/capabilities | jq .version
```

## Use it

An app gives the SDK the address and the token. With the [command line tool of the SDK](https://github.com/ThorFuchs/CirclePost-SDK/blob/main/docs/guides/command-line.md) it looks like this. `--ca-file ca.pem` is only for `localhost`.

<!-- run: not here, it needs the SDK -->
```bash
circlepost-cli -p anna profile create --label Anna \
  --server https://delivery.example --enrollment-token-file anna.token
```

Only the person who creates a Circle needs a token. The others join without one.

## What is in the directory

| Entry | Content |
|---|---|
| `data/` | The database with the encrypted messages |
| `admission/` | The signing key, and the SHA-256 of each access token |
| `tokens/` | The access tokens themselves. The server never sees this directory. You can delete a file once the person has it, but then you can no longer revoke that token by name |
| `.env` | The name, the image and the user that the server runs as |
| `compose.yaml`, `Caddyfile` | The two containers |

The server runs without root rights and can write only to `data/`. Only Caddy can be reached from outside.

Next: [Look after a server](operate.md).
