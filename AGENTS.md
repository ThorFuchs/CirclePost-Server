# Repository instructions

- This is an implementation of the CirclePost Protocol (a Delivery Service in Swift). The specification is CirclePost-Spec; never redefine wire semantics here. Disagreements become erratum proposals in CirclePost-Spec.
- Target exactly one edition. Update the vendored fixtures only together with that edition.
- Local development only: never deploy, create credentials, or claim conformance or qualification without explicit authorization and evidence.
- Run `swift test --package-path server` and `swift test --package-path monitor` before pushing (Swift 6.4). After a change to a manifest, also run `scripts/package-consumer-check.sh` on the commit: the root `Package.swift` repeats the library targets for apps.
- After a change to the HTTP surface, run `scripts/conformance-probes.sh <checkout of CirclePost-Spec>`. Its outcomes are observations; never report a case as PASS because of them.
- After a change to `Dockerfile` or `deploy/`, build the image and run `scripts/container-check.sh`. Only the owner sets a release tag; `release.yml` then publishes the image.
