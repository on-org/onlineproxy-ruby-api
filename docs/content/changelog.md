---
title: Changelog
description: Release notes of the onlineproxy Ruby gem.
navigation:
  order: 6
---

The full history is in [CHANGELOG.md](https://github.com/on-org/onlineproxy-ruby-api/blob/main/CHANGELOG.md).

## 1.0.0

First release.

- One client, `OnlineProxy::Client.new(api_key:)`, with four sections: `client.client` (Client API), `client.sale`, `client.orders`, `client.account` — the whole buyer API.
- Results are Hashes with the server's keys; money stays a decimal String.
- Typed errors by HTTP status: `ApiError`, `AuthError`, `BannedError`, `NotFoundError`, `ValidationError`, `RateLimitError` (`retry_after`), `TransportError`.
- Zero runtime dependencies (`Net::HTTP` + `JSON`), Ruby 3.0+.
- `OnlineProxy::MockOnlineProxy`, an offline fake of the API for your tests — see [Testing](/testing).
