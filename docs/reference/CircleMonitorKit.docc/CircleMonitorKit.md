# ``CircleMonitorKit``

What Circle Monitor is made of, without its windows.

## Overview

``ProviderHost`` runs a provider and its listeners inside the app. ``MonitorModel`` turns what they report into the state that the windows show, and ``ActivityLog`` keeps the requests and counts them.

The module holds metadata only. It has no access to messages or keys. ``Labels`` holds the words of the interface in German and English.

## Topics

### Run the server in the app

- ``ProviderHost``
- ``ProviderSession``
- ``MonitorSettings``
- ``ProviderHostError``

### Show what happens

- ``MonitorModel``
- ``ActivityLog``
- ``ActivityEntry``
- ``CircleActivity``
- ``MemberActivity``
- ``Labels``
