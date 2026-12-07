# Client API

> Balance, tariffs, buying one proxy, managing and rotating proxies — client.client.

The Client API (`https://onlineproxy.io/api/client/v1`) is the minimal integration: check prices, buy one proxy, manage it. A proxy here is the same object as an order in [`client.orders`](/orders): `proxy["id"]` works there too.

Filter: `{ geo_country:, geo_region:, geo_city:, geo_operator:, type: ["private" | "shared"], protocol: ["http" | "socks5"] }` — lists of Strings, empty or absent = any value.

Proxy: `{ "id", "login", "password", "protocol", "host", "port", "geo_country", "geo_city", "geo_operator", "private", "rotate_ip_url", "rotate_ip_freq", "rotate_ip_freq_options", "city_rotation", "rotate_city_freq", "start_at", "stop_at" }`. `login`/`password`/`geo_city`/`geo_operator` may be `nil`; `rotate_ip_url` is `nil` when the IP cannot be rotated on demand.

All methods can raise `AuthError` (401), `BannedError` (456), `RateLimitError` (429, 60 requests per minute) and `TransportError`.

## balance

Account balance in USD.

```ruby
balance # => { "balance" => String }
```

`balance` is a decimal String with 2 decimals, negative when below zero.

```ruby
client.client.balance["balance"] # => "97.50"
```

## filters

Filter values of the proxies available for purchase under the given filters.

```ruby
filters(filter = nil) # => { "geo_country" => [...], "geo_region" => [...], "geo_city" => [...], ... }
```

Keys: `geo_country` (Strings, may hold `nil`), `geo_region` (same), `geo_city` (`{ "geo_city", "geo_country" }`), `geo_operator` (`{ "geo_operator", "geo_country" }`), `type`, `protocol`. The server may send any list as an object with numeric keys (`{"0": "RU", "2": "BG"}`); the client always returns Arrays, in order.

```ruby
cities = client.client.filters(geo_country: ["DE"])["geo_city"]
```

Errors: `ValidationError` for malformed filters.

## tariffs

Purchase periods under the filters with their current minimum price.

```ruby
tariffs(filter = nil) # => [{ "period" => Integer, "price" => String }]
```

`[]` when nothing is available. Pass `period` and `price` unchanged to `order`.

```ruby
tariffs = client.client.tariffs(geo_country: ["DE"], type: ["private"])
```

## order

Buys one proxy and charges the balance. Not idempotent: each call buys a new proxy.

```ruby
order(period: Integer, price: String, filters: nil) # => proxy Hash
```

<table>
<thead>
  <tr>
    <th>
      Param
    </th>
    
    <th>
      Type
    </th>
    
    <th>
      Description
    </th>
  </tr>
</thead>

<tbody>
  <tr>
    <td>
      <code>
        filters
      </code>
    </td>
    
    <td>
      <code>
        Hash
      </code>
    </td>
    
    <td>
      A filter plus <code>
        city_rotation: true
      </code>
      
       (only proxies with city rotation). Use the same filters as for <code>
        tariffs
      </code>
      
      .
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        period
      </code>
    </td>
    
    <td>
      <code>
        Integer
      </code>
    </td>
    
    <td>
      Days, a <code>
        period
      </code>
      
       of <code>
        tariffs
      </code>
      
      .
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        price
      </code>
    </td>
    
    <td>
      <code>
        String
      </code>
    </td>
    
    <td>
      Must equal the current <code>
        price
      </code>
      
       of that period for the same filters (higher too is refused).
    </td>
  </tr>
</tbody>
</table>

```ruby
proxy = client.client.order(filters: { geo_country: ["DE"] }, period: 1, price: "2.50")
```

Errors: `ApiError` 400 `No proxies available to order` (nothing matches, or the price is not the current one) or `Low Balance`; `ValidationError` (a missing period, a price that is not a String).

## proxies

Your proxies, without pagination, in no guaranteed order.

```ruby
proxies(expired: nil) # => [proxy Hash]
```

Default: active proxies. `expired: true`: only finished ones (expired or refunded). Proxies of auto-renewal orders that have not started are in neither list.

```ruby
active = client.client.proxies
finished = client.client.proxies(expired: true)
```

## proxy

One proxy, in any state.

```ruby
proxy(id) # => proxy Hash
```

```ruby
proxy = client.client.proxy(3122)
```

Errors: `NotFoundError`, `AuthError` 403 (another account's proxy).

## update_proxy

Changes the automatic IP and city rotation frequency. `0` disables it.

```ruby
update_proxy(id, rotate_ip_freq: nil, rotate_city_freq: nil) # => proxy Hash
```

<table>
<thead>
  <tr>
    <th>
      Param
    </th>
    
    <th>
      Type
    </th>
    
    <th>
      Description
    </th>
  </tr>
</thead>

<tbody>
  <tr>
    <td>
      <code>
        rotate_ip_freq
      </code>
    </td>
    
    <td>
      <code>
        Integer
      </code>
    </td>
    
    <td>
      Minutes, 0–60. Non-zero needs <code>
        rotate_ip_url
      </code>
      
      .
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        rotate_city_freq
      </code>
    </td>
    
    <td>
      <code>
        0
      </code>
      
      , <code>
        2
      </code>
      
      , <code>
        8
      </code>
      
      , <code>
        12
      </code>
      
      , <code>
        24
      </code>
    </td>
    
    <td>
      Hours. Non-zero needs <code>
        city_rotation
      </code>
      
      .
    </td>
  </tr>
</tbody>
</table>

```ruby
proxy = client.client.update_proxy(3122, rotate_ip_freq: 5)
```

Errors: `ValidationError` (out of range, unsupported rotation), `ApiError` 400 `Proxy expired.`, `NotFoundError`.

## rotate_city

Queues a change of the proxy server within the same city. Once per 180 s per proxy.

```ruby
rotate_city(id) # => true
```

```ruby
client.client.rotate_city(3122)
```

Errors: `RateLimitError` (cooldown; `retry_after` holds the seconds left), `ApiError` 400 (no city rotation, or not active).

## fingerprint_profiles

TCP-fingerprint profiles a private proxy supports, and the current one.

```ruby
fingerprint_profiles(id) # => { "profiles" => [String], "current" => String | nil }
```

```ruby
profiles = client.client.fingerprint_profiles(3122)["profiles"]
```

Errors: `ApiError` 400 `Provider doesn't support fingerprint.` (shared proxy or provider without fingerprints).

## set_fingerprint

Sets the TCP-fingerprint profile, or resets it to the provider default with `nil`.

```ruby
set_fingerprint(id, value) # => true
```

```ruby
client.client.set_fingerprint(3122, "Windows 7")
client.client.set_fingerprint(3122, nil)
```

Errors: `ValidationError` (`Invalid fingerprint value.`), `ApiError` 400 (not active, provider error).

## rotate

Queues an IP rotation of the proxy. Once per 120 s per proxy. Authorized by the proxy's rotation token, not by the API token: no `Authorization` header is sent.

```ruby
rotate(token_or_url) # => true
```

Pass the whole `rotate_ip_url` or its `token` value. Anyone with that URL can rotate the IP: keep it secret.

```ruby
proxy = client.client.proxy(3122)
client.client.rotate(proxy["rotate_ip_url"]) if proxy["rotate_ip_url"]
```

`true` means the rotation is queued, not done. Errors: `RateLimitError` (cooldown), `ApiError` 400 `Proxy expired or doesn't exist.`, `ValidationError` (a missing or malformed token).
