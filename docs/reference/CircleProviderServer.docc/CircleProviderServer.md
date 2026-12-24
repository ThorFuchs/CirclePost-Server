# ``CircleProviderServer``

The HTTP listener in front of a provider, with or without TLS.

## Overview

``ProviderServer`` makes a Hummingbird application that passes each request to a provider. Without ``ServerTLS`` it speaks plain HTTP on this computer and stands in for the HTTPS address the clients sign. With it, the listener speaks HTTPS and is that address itself.

``ControlServer`` is a second listener for tests. It moves the clock and reopens the database. It listens on the loopback interface only and is not part of the protocol.

This module is for local development and claims no conformance.

## Topics

### Listen

- ``ProviderServer``
- ``ServerTLS``
- ``RequestLogEntry``

### Keep it tidy

- ``MaintenanceService``

### Test

- ``ControlServer``
