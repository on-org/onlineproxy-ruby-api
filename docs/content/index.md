---
title: onlineproxy-ruby-api
description: Zero-dependency Ruby client for the OnlineProxy API — buy mobile proxies, manage and rotate them.
---

## Install

Ruby 3.0 or newer. No runtime dependencies: the client uses `Net::HTTP` and `JSON` from the standard library.

::code-group
```bash [bundler]
bundle add onlineproxy
```

```bash [gem]
gem install onlineproxy
```
::

## Quick start

Check the balance, pick a tariff, buy a proxy, rotate its IP.

```ruby
require "onlineproxy"

client = OnlineProxy::Client.new(api_key: ENV["ONLINEPROXY_KEY"])

puts "balance: #{client.client.balance["balance"]} USD"

filters = { geo_country: ["DE"], type: ["private"] }
tariff = client.client.tariffs(filters).first or raise "nothing on sale"

# The price must be the current tariff price; the balance is charged.
proxy = client.client.order(filters: filters, period: tariff["period"], price: tariff["price"])
puts "#{proxy["protocol"]}://#{proxy["login"]}:#{proxy["password"]}@#{proxy["host"]}:#{proxy["port"]}"

client.client.rotate(proxy["rotate_ip_url"]) if proxy["rotate_ip_url"]
```

## Client options

```ruby
client = OnlineProxy::Client.new(
  api_key: "your-token",
  lang: "en",
  timeout: 15
)
```

| Option | Type | Default | Description |
|---|---|---|---|
| `api_key` | `String` | — | API token (`<id>\|<secret>`), sent as `Authorization: Bearer <api_key>`, never in the URL. Not needed for `client.rotate`, `sale.catalog`, `sale.countries`. |
| `base_url` | `String` | `https://onlineproxy.io/api/` | API root; the client appends `client/v1/…` or `v1/…`. Trailing slash optional. |
| `lang` | `String` | — | Language of server messages (`lang` query parameter), e.g. `en`, `ru`. Unset: the account language. |
| `timeout` | `Numeric` | `30` | Per-request timeout, **seconds** (connect, read and write each). |
| `transport` | object | `OnlineProxy::NetHttpTransport.new` | Anything with `call(method, url, headers, body, timeout)` returning `[status, headers, body]`: a proxy setup, custom TLS, or a fake in tests. |

`NetHttpTransport.new(**options)` passes `options` to `Net::HTTP.start` (`ca_file:`, `cert:`, `key:`, …). TLS is verified by default; the proxy comes from `http_proxy` / `https_proxy` / `no_proxy`. Every request sends `Accept: application/json` and `User-Agent: onlineproxy-ruby-api/<version>`.

Sections: [`client.client`](/client) (Client API: buy one proxy, manage, rotate), [`client.sale`](/sale) (catalog, pools, batch and deferred purchases), [`client.orders`](/orders) (bought orders), [`client.account`](/account) (balances, config). Offline testing: [MockOnlineProxy](/testing).

Results are plain `Hash`/`Array` values with the server's string keys (`proxy["host"]`). Money is a decimal `String` (`"2.50"`) — never a `Float` — except the `account.payment` amounts and `account.fee["percent"]`, which the server sends as numbers; dates are ISO-8601 strings. The `{"data": …}` wrapper of the `v1` API is removed, except for the paginated `orders.list`. The lists of `client.filters` are always `Array`s (the server may send objects with numeric keys).

Filters are a `Hash` of lists with the API's names: `{ geo_country: [...], geo_region: [...], geo_city: [...], geo_operator: [...], type: ["private"], protocol: ["http"] }` (empty or absent = any), plus `city_rotation: true` for purchases. An unknown key raises `ArgumentError` before any request, as does a path id that is not a positive `Integer`.

## Error handling

Every error is an `OnlineProxy::Error` (a `StandardError`). Branch on the class or `status`, never on `message`: it is localized.

| Class | When | Attributes |
|---|---|---|
| `ApiError` | Any error answer: 400 business refusals, 500, and HTTP 200 `{"error": "…"}` (billing errors of `sale.order_many`, `sale.batch_order`, `account.check_balance`). | `status`, `message`, `errors`, `body` |
| `AuthError` | 401 (missing or wrong token, API access disabled, IP not allowed) or 403 (another account's resource). Subclass of `ApiError`. | as `ApiError` |
| `BannedError` | 456: the account is banned. Subclass of `ApiError`. | as `ApiError` |
| `NotFoundError` | 404: unknown id. Subclass of `ApiError`. | as `ApiError` |
| `ValidationError` | 422; `errors` maps a field path (`filters.type`) to messages. Subclass of `ApiError`. | as `ApiError` |
| `RateLimitError` | 429: rate limit (60/min Client API, 120/min `v1`) or a per-proxy cooldown. Subclass of `ApiError`. | `retry_after` (seconds, `nil` without `Retry-After`) |
| `TransportError` | Network error, request timeout, or a body that is not JSON. | `status` (`nil` without a response), `body` (first 500 chars) |

```ruby
begin
  client.orders.rotate(3122)
rescue OnlineProxy::RateLimitError => e
  puts "retry in #{e.retry_after || 60} s"
rescue OnlineProxy::ValidationError => e
  p e.errors
rescue OnlineProxy::ApiError => e
  warn "#{e.status}: #{e.message}"
end
```
