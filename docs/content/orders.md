---
title: Orders
description: Bought orders — list, settings, rotation, credentials, VPN config, protocol change, recovery, feedback — client.orders.
navigation:
  order: 3
---

An order is a bought proxy; its `id` is the proxy `id` of the [Client API](/client).

Order: `{ "id", "proxy_id", "user_id", "login", "password", "protocol", "host", "port", "ip_version", "private", "geo_country", "geo_region", "geo_city", "geo_operator", "rotate_ip_token", "rotate_ip_freq", "ip_rotated_at", "city_rotation", "rotate_city_freq", "city_rotated_at", "credentials_changed_at", "credentials_change_seen_at", "fingerprint", "price", "fee", "income", "bonus", "prolong_period", "prolong_status", "prolong_order_id", "period", "batch_order_id", "stop_at", "created_at", "updated_at" }`. Money fields are decimal Strings.

All methods can raise `AuthError` (401, or 403 for another account's order), `NotFoundError`, `BannedError`, `RateLimitError` and `TransportError`.

## list

Your orders, newest first, 15 per page.

```ruby
list(from: nil, to: nil, page: nil) # => { "data" => [...], "links" => {...}, "meta" => {...} }
```

| Param | Type | Description |
|---|---|---|
| `from`, `to` | `String` | Creation time bounds, inclusive. Prefer ISO-8601 with an offset: a value without one is read as UTC+3. |
| `page` | `Integer` | From 1. |

The whole paginator is returned: `links` `{ "first", "last", "prev", "next" }`, `meta` `{ "current_page", "from", "last_page", "links", "path", "per_page", "to", "total" }` (`from`/`to` are `nil` on an empty page). Each item is an order plus `proxy`, `cashback`, `debit_bonus_transaction`, `credit_bonus_transaction`.

```ruby
page = client.orders.list(page: 1)
puts "#{page["meta"]["total"]} orders"
```

## update

Changes rotation intervals and auto-renewal; omitted keys keep their values.

```ruby
update(id, rotate_ip_freq: Integer, rotate_city_freq: Integer, prolong_period: Integer) # => order Hash
```

| Param | Type | Description |
|---|---|---|
| `rotate_ip_freq` | `Integer` | Minutes, 0–60; `0` — off. |
| `rotate_city_freq` | `0`, `2`, `8`, `12`, `24` | Hours; `0` — off. |
| `prolong_period` | `Integer`, `nil` | Auto-renewal period, days; `nil` turns it off (it is sent as `null`, so pass the key only when you mean it). |

```ruby
order = client.orders.update(3122, prolong_period: 30)
client.orders.update(3122, prolong_period: nil) # auto-renewal off
```

Errors: `ValidationError` (`The selected renewal period is not available.`, `Renewal is not available.`), `ApiError` 400 `Proxy expired.`.

## rotate

Queues an IP rotation. Once per 60 s per order.

```ruby
rotate(id) # => { "rotate_ip_available_in" => Integer }
```

```ruby
wait = client.orders.rotate(3122)["rotate_ip_available_in"]
```

Errors: `RateLimitError` (cooldown), `ApiError` 400 (no IP rotation, or not active).

## credentials

Current connection settings of an active order. 10 requests per minute per user.

```ruby
credentials(id) # => { "protocol", "host", "port", "login", "password" }
```

```ruby
creds = client.orders.credentials(3122)
```

Errors: `ApiError` 400 `Order is not on sale`.

## external_ip

The IP address seen through the proxy. Can take about 10 s.

```ruby
external_ip(id) # => { "ip" => String }
```

```ruby
ip = client.orders.external_ip(3122)["ip"]
```

Errors: `ApiError` 400 (not active, IP not determined).

## vpn_config

Downloads the OpenVPN configuration of an active order whose provider supports it.

```ruby
vpn_config(id) # => OnlineProxy::VpnConfig
```

`OnlineProxy::VpnConfig` is a `Struct` with `content_type` (`"text/plain"` for a `config.ovpn`, or `"application/zip"`, depending on the provider), `filename` (from `Content-Disposition`, `nil` when absent) and `bytes` (a binary String).

```ruby
file = client.orders.vpn_config(3122)
File.binwrite(file.filename || "config.ovpn", file.bytes)
```

Errors: `ApiError` 400 (not active, no VPN), `ApiError` 500 (invalid provider answer).

## change_protocol

Switches the proxy to another protocol, at most twice per order. Credentials or even the proxy may change: apply the `to` values.

```ruby
change_protocol(id, protocol) # => { "id", "order_id", "changes", "created_at", "updated_at" }
```

`changes`: any of `protocol`, `login`, `password`, `host`, `port`, `proxy_id`, each `{ "from", "to" }`.

```ruby
changes = client.orders.change_protocol(3122, "socks5")["changes"]
```

Errors: `ApiError` 400 `Protocol change is not available.`, `RateLimitError` (a change in progress, `retry_after` `nil`), `ValidationError`.

## recover

Queues a recovery of a non-working private proxy: health check, reboot, check again and, with `replace_allowed`, a replacement.

```ruby
recover(id, replace_allowed: true) # => recovery Hash
```

Recovery: `{ "id", "order_id", "replace_allowed", "state", "precheck", "reboot", "postcheck", "replace", "replace_changes", "status", "ticket_id", "available_in", "created_at", "updated_at" }`. `status` is `nil` while in progress.

```ruby
recovery = client.orders.recover(3122, replace_allowed: false)
```

Errors: `ApiError` 400 `Recovery is not supported.` / `Order is not on sale`, `RateLimitError` (the previous recovery is not finished, or the reboot interval).

## recovery

A recovery; poll it until `status` is not `nil`.

```ruby
recovery(recovery_id) # => recovery Hash
```

```ruby
status = client.orders.recovery(7)["status"]
```

Errors: `NotFoundError` `ProxyRecovery not found.`.

## feedback

Creates the order feedback, or updates it; omitted fields keep their values.

```ruby
feedback(id, rating: nil, review: nil) # => { "id", "order_id", "rating", "review", "created_at", "updated_at" }
```

`rating`: `true` — good, `false` — bad. `review`: 4–255 characters.

```ruby
client.orders.feedback(3122, rating: true, review: "Stable and fast")
```

Errors: `ValidationError`.
