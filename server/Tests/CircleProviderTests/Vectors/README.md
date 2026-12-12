# Test vectors

- `ed25519-strict-noble.txt`: Ed25519 strict-verification agreement with noble-ed25519.
- `admission-rfc9578-issuer.pem`, `admission-rfc9578-issuer-spki.hex`: the issuer private key `skI` and public key `pkI` of RFC 9578 Appendix A.2 (Issuance Protocol 2), transcribed from the RFC text. The admission tests use them as the issuer key, so the advertised RSASSA-PSS SubjectPublicKeyInfo is checked byte for byte against the RFC.
