# Testing

> Test your integration offline with MockOnlineProxy — no network, token or money.

`OnlineProxy::MockOnlineProxy` is an in-process fake of the OnlineProxy API that ships with the gem. It is a transport that answers like the real backend — same shapes, same statuses and messages, `Retry-After` on cooldowns — and keeps a balance, offers, orders and their rotation times. Your code talks to a normal `OnlineProxy::Client`, so nothing in it changes for tests. It is deterministic: ids, logins, ports and rotation tokens come from a counter, and time stands still until you call `advance_clock`.

## Setup

```ruby
require "onlineproxy" # MockOnlineProxy is autoloaded on first use; `require "onlineproxy/mock"` works too

mock = OnlineProxy::MockOnlineProxy.new(balance: "10.00")
client = mock.client # an OnlineProxy::Client wired to the mock
```

```ruby
OnlineProxy::MockOnlineProxy.new(api_key: "mock-key", balance: "100.00", offers: nil, clock: nil)
```

<table>
<thead>
  <tr>
    <th>
      Option
    </th>
    
    <th>
      Default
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
        api_key
      </code>
    </td>
    
    <td>
      <code>
        "mock-key"
      </code>
    </td>
    
    <td>
      Token the mock accepts. <code>
        mock.client
      </code>
      
       uses it; <code>
        mock.client(api_key: "x")
      </code>
      
       tests a wrong one (401).
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        balance
      </code>
    </td>
    
    <td>
      <code>
        "100.00"
      </code>
    </td>
    
    <td>
      Starting balance, USD, a decimal String.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        offers
      </code>
    </td>
    
    <td>
      DE private and US shared, see below
    </td>
    
    <td>
      What is on sale.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        clock
      </code>
    </td>
    
    <td>
      <code>
        2026-01-01T00:00:00Z
      </code>
    </td>
    
    <td>
      Start of the mock clock, a <code>
        Time
      </code>
      
       or an ISO-8601 String; it moves only with <code>
        advance_clock
      </code>
      
      .
    </td>
  </tr>
</tbody>
</table>

An offer is a Hash: `{ country:, type:, operator:, city:, region: nil, protocol: ["http", "socks5"], prices: { 1 => "2.50" }, stock:, city_rotation: nil }` (`region` defaults to the city, `city_rotation` to `true` for private). Defaults:

<table>
<thead>
  <tr>
    <th>
      country
    </th>
    
    <th>
      type
    </th>
    
    <th>
      operator / city
    </th>
    
    <th>
      prices (1 / 7 / 30 days)
    </th>
    
    <th>
      stock
    </th>
    
    <th>
      city rotation
    </th>
  </tr>
</thead>

<tbody>
  <tr>
    <td>
      <code>
        DE
      </code>
    </td>
    
    <td>
      <code>
        private
      </code>
    </td>
    
    <td>
      Vodafone / Berlin
    </td>
    
    <td>
      <code>
        2.50
      </code>
      
       / <code>
        12.00
      </code>
      
       / <code>
        40.00
      </code>
    </td>
    
    <td>
      5
    </td>
    
    <td>
      yes
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        US
      </code>
    </td>
    
    <td>
      <code>
        shared
      </code>
    </td>
    
    <td>
      Verizon / New York
    </td>
    
    <td>
      <code>
        0.90
      </code>
      
       / <code>
        5.00
      </code>
      
       / <code>
        18.00
      </code>
    </td>
    
    <td>
      5
    </td>
    
    <td>
      no
    </td>
  </tr>
</tbody>
</table>

`mock.client(**options)` takes the usual [client options](/#client-options) except `transport:`. To build the client yourself, pass `mock.transport` (the mock itself) as `transport:`; any `base_url` works:

```ruby
mock = OnlineProxy::MockOnlineProxy.new
client = OnlineProxy::Client.new(api_key: "mock-key", transport: mock.transport)
```

## A full example

Buy a proxy, rotate its IP, hit the 120-second cooldown, move the clock, rotate again. No sleeping: the cooldown follows the mock clock.

```ruby
require "minitest/autorun"
require "onlineproxy"

class RotateTest < Minitest::Test
  def test_rotates_waits_out_the_cooldown_rotates_again
    mock = OnlineProxy::MockOnlineProxy.new(balance: "10.00")
    client = mock.client

    tariff = client.client.tariffs(geo_country: ["DE"]).first
    proxy = client.client.order(filters: { geo_country: ["DE"] }, period: tariff["period"], price: tariff["price"])
    assert_equal "7.50", mock.balance

    client.client.rotate(proxy["rotate_ip_url"])
    error = assert_raises(OnlineProxy::RateLimitError) { client.client.rotate(proxy["rotate_ip_url"]) }
    assert_equal 120, error.retry_after

    mock.advance_clock(120)
    assert client.client.rotate(proxy["rotate_ip_url"])
  end
end
```

## Errors

`fail_next(status, body = nil, path: nil)` makes the next request (or the next one to `path`, relative to `/api/`) answer that status. Without a body it sends the server's default: `{"message": "Unauthenticated."}` for 401, `Too Many Attempts.` plus `Retry-After: 60` for 429, `Banned` for 456, `{message, errors: {}}` for 422. `fail_next(200, { "error" => "WARNING_LOW_BALANCE" })` reproduces the billing answer the server sends with HTTP 200. `fail_next_transport(status: 502, path: nil)` makes the next request fail with a non-JSON body (`TransportError`).

```ruby
def test_maps_server_failures_to_typed_errors
  mock = OnlineProxy::MockOnlineProxy.new
  client = mock.client

  mock.fail_next(456)
  assert_raises(OnlineProxy::BannedError) { client.client.balance }

  mock.fail_next(200, { "error" => "WARNING_LOW_BALANCE" }, path: "v1/sale/order")
  error = assert_raises(OnlineProxy::ApiError) { client.sale.order_many(period: 1, price: "2.50") }
  assert_equal [200, "WARNING_LOW_BALANCE"], [error.status, error.message]

  mock.fail_next_transport(status: 503)
  assert_raises(OnlineProxy::TransportError) { client.client.balance }

  assert_equal({ "balance" => "100.00" }, client.client.balance) # one-shot
end
```

The state produces the real errors too: 401 `Unauthenticated.` without a valid token, 404 `Order not found.` for an unknown id, 422 with `errors` for invalid parameters, 400 `No proxies available to order` for a wrong price or no stock, `Low Balance` / `Insufficient funds.` when the balance is short, `Order is not on sale` / `Proxy expired.` for an expired order, 429 with `Retry-After` on the rotation cooldowns (token 120 s, order 60 s, city 180 s).

## Inspecting requests

`mock.requests` lists every request received as `{ method:, path:, query:, body:, headers: }`: `path` relative to `/api/`, `query` with String keys (repeated `geo_country[]` values as an Array), `body` the parsed JSON (`nil` without one), header names lowercase.

```ruby
def test_sends_filters_with_brackets
  mock = OnlineProxy::MockOnlineProxy.new
  mock.client.client.tariffs(geo_country: %w[DE US])

  request = mock.requests.first
  assert_equal ["GET", "client/v1/tariffs", { "geo_country[]" => %w[DE US] }], request.values_at(:method, :path, :query)
  assert_equal "Bearer mock-key", request[:headers]["authorization"]
end
```

## Control API

<table>
<thead>
  <tr>
    <th>
      Member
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
        client(**options)
      </code>
    </td>
    
    <td>
      A normal <code>
        OnlineProxy::Client
      </code>
      
       wired to the mock.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        transport
      </code>
    </td>
    
    <td>
      The mock itself (it implements <code>
        call(method, url, headers, body, timeout)
      </code>
      
      ).
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        set_balance(amount)
      </code>
      
       / <code>
        balance
      </code>
    </td>
    
    <td>
      Set / read the balance, a decimal String.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        add_offer(offer)
      </code>
    </td>
    
    <td>
      Put an offer on sale.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        set_stock(country, type, count)
      </code>
    </td>
    
    <td>
      Set the stock of an offer; raises <code>
        ArgumentError
      </code>
      
       for an unknown one.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        advance_clock(seconds)
      </code>
    </td>
    
    <td>
      Move time forward: cooldowns run down, orders expire.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        expire(order_id)
      </code>
    </td>
    
    <td>
      The order ends now.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        fail_next(status, body = nil, path: nil)
      </code>
    </td>
    
    <td>
      The next request answers that status and body.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        fail_next_transport(status: 502, path: nil)
      </code>
    </td>
    
    <td>
      The next request fails with a non-JSON body.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        orders
      </code>
    </td>
    
    <td>
      Copies of the bought orders (<code>
        MockOnlineProxy::Order
      </code>
      
       Structs: <code>
        id
      </code>
      
      , <code>
        stop_at
      </code>
      
      , <code>
        batch_order_id
      </code>
      
      , …), for assertions.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        requests
      </code>
    </td>
    
    <td>
      Log of the requests received (a copy).
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        reset
      </code>
    </td>
    
    <td>
      Back to the constructor's state (balance, offers, clock).
    </td>
  </tr>
</tbody>
</table>

## What the mock does

- **Client API**: `filters` lists the values of offers in stock (`geo_country` arrives as an object with numeric keys when there are more than two countries, as on the server — the client normalizes it); `tariffs` gives the minimum price per period; `order` takes the exact minimum price, charges the balance and lowers the stock; `proxies` splits active and expired by the clock; `update_proxy` validates the frequencies; fingerprints work on private proxies only.
- **Sale**: `catalog`, `countries`, `pools` and `offer` are derived from the offers; `order_many` buys at an exact pool price; `batch_order` buys all `count` at once or answers 400; showcase purchases (`proxy_id`) are not modelled (422 `The proxy_id is invalid.`); subscriptions and deferred orders are stored (deferred ones stay `new`: nothing links them to a top-up).
- **Orders**: paginated 15 per page with `links`/`meta`; `external_ip` is `192.0.2.<id mod 256>`; `vpn_config` is a `text/plain` `config.ovpn`; `change_protocol` switches protocol and port (at most twice); `recover` succeeds at once; `feedback` answers 201, then 200.
- **Account**: `payment` amounts are numbers, bonus `nil`; `check_balance` uses the money balance only; `periods` `[1, 7, 14, 30]`; `fee` 30 % / `0.30`.
- Not imitated: the global rate limits (60/120 per minute), bonuses, reboot intervals of recoveries, another account's resources (403).
