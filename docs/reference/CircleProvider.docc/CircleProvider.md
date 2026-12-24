# ``CircleProvider``

The Delivery Service without HTTP: it takes one raw request and gives one answer.

## Overview

``CircleProvider/CircleProvider`` checks the address, the signature and the limits, carries out the operation and stores the result in one SQLite database. An HTTP server hands it each request as a ``ProviderRequest`` and sends back the ``ProviderResponse``. The package `CircleProviderServer` does that with Hummingbird.

It never sees a readable message. ``ProviderEvent`` and ``ProviderOverview`` hold metadata only: no message, key, signature or commitment.

The rules are those of the CirclePost protocol. This module is for local development and claims no conformance.

## Topics

### Run a provider

- ``CircleProvider/CircleProvider``
- ``Capabilities``
- ``ServiceOffer``
- ``AdmissionConfiguration``
- ``ProviderClock``
- ``StoreError``

### Requests and answers

- ``ProviderRequest``
- ``ProviderHeader``
- ``ProviderResponse``

### See what happens

- ``ProviderEvent``
- ``ProviderOverview``
- ``CircleOverview``
- ``MemberOverview``

### Clean up

- ``MaintenanceReport``
- ``RetirementOutcome``
