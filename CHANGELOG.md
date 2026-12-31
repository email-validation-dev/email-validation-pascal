# Changelog

All notable changes to the Pascal SDK. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and the version follows [Semantic Versioning](https://semver.org/).

## [1.0.1] - 2026-12-31

### Security

- Security fixes. Please update to 1.0.1.

## [1.0.0] - 2026-12-30

### Added

- `CreateJob` sends an `Idempotency-Key`, the same on every attempt of one call, so a list sent again after a lost
  answer makes one job and is charged once. It is retried after a network failure or a timeout, and after a `409` with
  `Retry-After` (the first upload is still being stored). `IdempotencyKey` sets your own key, for a program that may run
  twice.
- The first version: validate, credits, usage, status, bulk jobs and webhook verification and signing, with the
  API's vocabulary and `EU_BASE_URL`. Bulk jobs are created from a list, text, bytes, a file path or a stream; get,
  start, cancel and wait work on them, and results come whole, as a stream, by range or as a download with resume.
- Its own HTTP/1.1 client on the system's sockets, with OpenSSL loaded at run time: TLS 1.2 or later, verified
  against the system's trust store with the host name checked. Redirects are never followed and every request gets
  a fresh connection. With its own SHA-256 it needs nothing beyond Free Pascal 3.2.
