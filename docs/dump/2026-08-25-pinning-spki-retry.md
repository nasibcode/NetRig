# 2026-08-25 — Pinning SPKI, retry policy, refresh gate

## Context

Code review: pinning hashed raw `SecKey` bytes; mismatch surfaced as cancel; `RetryInterceptor.policy` was ignored because encode stamped `.default`; auth errors were retryable; refresh gate cleared `inFlight` on waiter cancel.

## Tried / rejected

- Mapping pinning failure only via session-level `lastMismatchHost` — racy under concurrent tasks
- Holding the actor with `withCheckedThrowingContinuation(isolation:)` while refresh runs — deadlocks `finish`
- Hashing `SecKeyCopyExternalRepresentation` as “SPKI” — not RFC 7469; OpenSSL/OkHttp pins never match
- Emitting `NetworkEventPhase.retried` from `RetryInterceptor` without an observer hook — skipped; sample copy updated instead

## Kept

- SPKI = SHA-256 of SubjectPublicKeyInfo DER extracted from the certificate
- Per-request `URLSessionTaskDelegate` so mismatch maps to `NetRigError.pinning`
- `PreparedRequest.retryPolicy` optional; interceptor policy applies unless the endpoint sets one
- Auth/pinning errors `blocksAutomaticRetry`
- Refresh gate clears `inFlight` only when the inner task finishes
- Owned `URLSession` is invalidated in `deinit`

## Files

- `Sources/NetRig/{Pinning,Transport,Interceptors,NetRigError,RequestEncoder}.swift`
- `Tests/NetRigTests/NetRigTests.swift`
- `docs/DEVELOPER.md`, `SampleApp/NetRigSample/Labs.swift`
