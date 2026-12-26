<!-- description: Give and end access, update the server, and know what to do when its data is lost. -->
# Look after a server

This page continues [Run it in a container](container.md). The commands run in the checkout, and `~/circlepost` is the directory of the server.

## Give and end access

The server reads its access tokens when it starts, so restart it after a change. Clients simply try again.

<!-- run: not here, scripts/container-check.sh does it with the image -->
```bash
deploy/circlepost.sh token ~/circlepost ben
deploy/circlepost.sh revoke ~/circlepost anna
docker compose --project-directory ~/circlepost restart server
```

The app of a revoked person gets no new admission tokens. Those it has fetched already still work, at most 20 for each day. Circles that exist go on until their members leave, because the server does not know who created them.

The signing key ends after a year. In the last 60 days `deploy/circlepost.sh key ~/circlepost` adds the next one, and the old one stays valid until its end. Before that the command changes nothing.

## Watch it

<!-- run: not here, it needs a running container -->
```bash
docker compose --project-directory ~/circlepost logs -f server
```

There is one line for each answered request, with the method, the address, the status and the error code. The address holds the ID of the Circle. It never shows a header or a body. Compose keeps the last 30 MB.

A line with `"kind":"maintenance"` reports a cleanup: expired messages and closed Circles are deleted when the server starts and then every hour. If `faultyCircles` is not 0, the server found a Circle whose data contradicts itself, and answers 503 for it.

The clock of the computer has to be right and must not go back. The server answers 503 until the time has caught up with what it has already seen.

## Update it

The file `.env` in the directory of the server names the version. Put the new one there and let Compose replace the container. The data stays.

<!-- run: not here, it needs a running container -->
```bash
cd ~/circlepost
sed -i.old 's/^\(CIRCLEPOST_IMAGE=.*\):.*/\1:0.1.0/' .env
docker compose up -d server
```

- Read the notes of the version first. A new edition of the protocol refuses the data of an earlier one. Its Circles then end, and people form new ones.
- Never run two servers with the same data, and don't start an older version on data that a newer one has used.

## There is no backup, on purpose

Do not restore an old copy of `data/`, and leave it out of the backups and snapshots of the computer. An old copy would accept requests a second time, bring back keys that have been replaced, and open Circles that are closed. The protocol forbids it in [CP-BR-001](https://github.com/ThorFuchs/CirclePost-Spec/blob/main/spec/profiles/CP-BR-001-backup-and-recovery.md).

This loses less than it seems to. The server only holds messages for a limited time. The history is on the devices of the members.

If the data is lost or damaged:

1. Stop the server with `docker compose down`.
2. Set up a new one with a **new name**, and give out new tokens. The old name must not come back with empty data.
3. The members form new Circles there.

## Before you let others in

- Tell them that this is a preview, and to send test messages only.
- Nobody has tried this setup under load. The address is public: anybody can send requests, and only creating a Circle needs a token. Caddy sees the IP addresses, but doesn't write them down with this configuration.
- Report a weakness [privately](https://github.com/ThorFuchs/CirclePost-Server/security/advisories/new).
