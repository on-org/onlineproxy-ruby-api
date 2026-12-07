# Changelog
All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0] - 2026-12-07

First release: a port of `onlinesim-ruby-api` 2.x to the OnlineProxy API, with the semantics of `onlineproxy-js-api` 2.0.0.

### Added

- `OnlineProxy::Client.new(api_key:, base_url:, lang:, timeout:, transport:)` with four sections:
  - `client.client` (Client API, `client/v1`): `balance`, `filters`, `tariffs`, `order`, `proxies`, `proxy`, `update_proxy`, `rotate_city`, `fingerprint_profiles`, `set_fingerprint`, `rotate` (by the proxy's rotation token or `rotate_ip_url`, no bearer token).
  - `client.sale` (`v1/sale`, `v1/deferred-orders`): `catalog`, `countries`, `pools`, `offer`, `order_many`, `batch_order`, `subscribe`, `deferred_orders`, `create_deferred_order`.
  - `client.orders` (`v1/orders`, `v1/proxy-recoveries`): `list`, `update`, `rotate`, `credentials`, `external_ip`, `vpn_config` (`OnlineProxy::VpnConfig`), `change_protocol`, `recover`, `recovery`, `feedback`.
  - `client.account` (`v1/user`, `v1/config`): `payment`, `check_balance`, `periods`, `fee`.
- Results are Hashes with the server's keys; money stays a decimal String; `client.filters` lists are normalized to Arrays; the `{"data": …}` wrapper of `v1` is removed except for `orders.list`.
- Errors by HTTP status: `ApiError` (`status`, `message`, `errors`, `body`) with `AuthError` (401/403), `BannedError` (456), `NotFoundError` (404), `ValidationError` (422), `RateLimitError` (429, `retry_after`); HTTP 200 `{"error": …}` billing answers raise `ApiError`; `TransportError` for network errors, timeouts and non-JSON bodies.
- `Accept: application/json` and `User-Agent: onlineproxy-ruby-api/<version>` on every request, `lang` option, per-request timeout, injectable transport (`OnlineProxy::NetHttpTransport` by default, zero runtime dependencies).
- `OnlineProxy::MockOnlineProxy`: a built-in, in-process fake of the API for testing integrations offline (balance, offers, orders, cooldowns on an injected clock, `fail_next`, `fail_next_transport`, request log). Autoloaded by `require "onlineproxy"`. See the [testing guide](https://on-org.github.io/onlineproxy-ruby-api/testing).
- Docs site, CI on Ruby 3.0 and the latest Ruby with RuboCop, `gem build --strict` and an installed-artifact smoke test, RubyGems trusted-publishing release workflow.
