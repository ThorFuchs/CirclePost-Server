## What and why

<!-- One change per pull request. Link the issue it resolves. -->

## Checks

<!-- Say what you did not run. CI runs the rest. -->

- [ ] `swift test --package-path server` and `swift test --package-path monitor` pass
- [ ] After a manifest change: `scripts/package-consumer-check.sh` passes
- [ ] After a change to `Dockerfile` or `deploy/`: `scripts/container-check.sh` passes
- [ ] `CHANGELOG.md` has an entry under "Unreleased" if a user would notice the change
