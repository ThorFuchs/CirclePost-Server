<!-- description: Every option of circle-provider, and what the origin is for. -->
# Options of circle-provider

`--capabilities` is required. Everything else has a default for use on one computer.

| Option | Default | Meaning |
|---|---|---|
| `--capabilities FILE` | required | What the server offers: the discovery fixture of edition 0.1.0-draft.23, `vendor/circlepost-spec/capabilities-core.json` |
| `--origin URL` | `https://provider.example:8443` | The address that clients pin and sign |
| `--host ADDRESS` | `127.0.0.1` | The address to listen on. `0.0.0.0` is every network interface |
| `--port N` | any free port | The port to listen on. The start line names it |
| `--dir DIRECTORY` | a new temporary directory | Holds the database `circle-provider.sqlite` |
| `--tls-certificate FILE` | off | PEM certificate chain. The server then speaks HTTPS itself, see [TLS on the local network](tls.md) |
| `--tls-key FILE` | off | The unencrypted PEM key of that certificate. Both options belong together |
| `--admission FILE` | off | Asks for a token before a new Circle is created, see [Client admission](admission.md) |
| `--control-port N` | off | A second listener on the loopback interface that moves the test clock, see [Test clock and restart](test-clock.md) |

## Origin and listen address

Clients sign every request for one origin, and the origin is always HTTPS. The server checks the signature against `--origin`, not against the address it listens on.

- **On one computer** the server speaks plain HTTP and stands in for the HTTPS address. A client signs for the origin and connects to the port.
- **On the local network** the server speaks HTTPS itself. The origin is then the address the devices use, with the port.

## Keep the data

With `--dir` a later start finds the same Circles. A store of an earlier edition is refused and never converted, because its Circles follow other rules.

## What it prints

One line of JSON for the start, one for each answered request, one for each cleanup, and one for each use of the test control. A request line holds the method, the address, the status and the error code. It never holds a header or a body.
