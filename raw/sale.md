# Sale

> Catalog, pools, purchases, batch orders, stock subscriptions and deferred orders — client.sale.

The sale part of the cabinet API (`https://onlineproxy.io/api/v1`). Prices are grouped into pools: one per period, country, type and price. Buy at a pool `price` exactly.

Purchase filters: `{ geo_country:, geo_region:, geo_city:, geo_operator:, type:, protocol:, city_rotation: }` — lists (empty = any) plus a boolean. The server echoes stored filters with every key present (`{ "geo_country" => [], …, "city_rotation" => false }`). Periods are days: `1`, `7`, `14`, `30`.

All methods except `catalog` and `countries` need a token and can raise `AuthError`, `BannedError`, `RateLimitError` (120 requests per minute) and `TransportError`.

## catalog

Public price overview per country. No token needed.

```ruby
catalog # => [{ "country", "types", "periods" }]
```

`types`: `[{ "type" => "shared", "price" }, { "type" => "private", "price" }]`; `periods`: `[{ "period" => 1 | 7 | 30, "types" }]`. `price` is `nil` when not in stock.

```ruby
catalog = client.sale.catalog
```

## countries

Country codes enabled for the catalog, sorted. No token needed. Not the list of countries in stock.

```ruby
countries # => [String]
```

```ruby
codes = client.sale.countries # => ["AD", "AE", ...]
```

## pools

Sale pools with the stock at each price.

```ruby
pools(filter = nil, period: nil, city_rotation: nil) # => [{ "filters", "count", "price", "period" }]
```

`filters` of a pool: `{ "geo_country", "type" }`; `count` is the stock at that price.

```ruby
pools = client.sale.pools({ geo_country: ["DE"] }, period: 7)
```

Errors: `ValidationError`.

## offer

What `count` purchases of a pool would get. Here `filters[:type]` is a single String.

```ruby
offer(filters: Hash, period: Integer, price: String, count: Integer) # => offer Hash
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
      Purchase filters with a required single <code>
        type: "private"
      </code>
      
       or <code>
        "shared"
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
      Days.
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
      A pool price.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        count
      </code>
    </td>
    
    <td>
      <code>
        Integer
      </code>
    </td>
    
    <td>
      1–10.
    </td>
  </tr>
</tbody>
</table>

Offer: `{ "geo_city" => [String], "geo_operator" => [String], "rotate" => { "configurable", "freq" } | nil, "network" => ["3g" | "4g" | "5g"], "vpn", "fingerprint_supported" }`.

```ruby
offer = client.sale.offer(filters: { type: "shared", geo_country: ["US"] }, period: 7, price: "5.00", count: 2)
```

Errors: `ApiError` 400 `No proxies available to order` (no pool at this price or not enough stock), `ValidationError`.

## order_many

Buys one proxy from a pool and debits the balance (bonus balance first, up to 30 % of the price). Synchronous: returns the created order. The name is kept for parity with the other SDKs.

```ruby
order_many(period: Integer, price: String, filters: nil, proxy_id: nil, referrer_shop_id: nil) # => order Hash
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
      Pool filters.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        period
      </code>
      
      , <code>
        price
      </code>
    </td>
    
    <td>
      
    </td>
    
    <td>
      The pool's period and exact price.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        proxy_id
      </code>
      
      , <code>
        referrer_shop_id
      </code>
    </td>
    
    <td>
      <code>
        Integer
      </code>
      
      , <code>
        String
      </code>
    </td>
    
    <td>
      Showcase purchase of a seller's proxy: both together.
    </td>
  </tr>
</tbody>
</table>

```ruby
order = client.sale.order_many(filters: { geo_country: ["DE"] }, period: 1, price: "2.50")
```

Errors: `ApiError` 400 `Insufficient funds.` / `No proxies available to order`, `ApiError` with `status` 200 for a billing error (`Payment not found!`), `ValidationError`.

## batch_order

Queues the purchase of 2–10 proxies from one pool. A background job buys them; the created orders carry `batch_order_id`.

```ruby
batch_order(period: Integer, price: String, count: Integer, filters: nil) # => batch Hash
```

Batch: `{ "id", "user_id", "filters", "period", "price", "count", "status", "created_at", "updated_at" }`; `status` is `"new"` in this answer.

```ruby
batch = client.sale.batch_order(filters: { geo_country: ["US"] }, period: 7, price: "5.00", count: 3)
```

Errors: `ApiError` 400 `Insufficient funds.` / `No proxies available to order`, `ApiError` status 200 (billing), `ValidationError`.

## subscribe

E-mail notification once matching proxies are in stock.

```ruby
subscribe(email: String, filters: nil, period: nil) # => subscription Hash
```

An identical open subscription is returned unchanged. Subscription: `{ "id", "user_id", "email", "filters", "period", "check_at", "satisfied_at", "created_at", "updated_at" }`.

```ruby
sub = client.sale.subscribe(filters: { geo_country: ["FR"] }, email: "me@example.com")
```

Errors: `ApiError` 400 `Proxy in stock` (buy instead), `RateLimitError` with `retry_after` `nil` at 25 subscriptions, `ValidationError`.

## deferred_orders

Your deferred orders, not paginated.

```ruby
deferred_orders(status: nil, recent: nil) # => [deferred order Hash]
```

`recent: true` — only those updated within 30 minutes. `status`: `new`, `pending`, `success`, `missing`, `low_balance`, `failed`, `expired`.

```ruby
pending = client.sale.deferred_orders(status: "pending")
```

## create_deferred_order

Saves a purchase to run after a balance top-up that references its id. No balance check, no debit now.

```ruby
create_deferred_order(period: Integer, price: String, filters: nil, proxy_id: nil, referrer_shop_id: nil) # => deferred order Hash
```

Deferred order: `{ "id", "user_id", "payment_order_id", "shop_user_id", "proxy_id", "filters", "period", "price", "test_allow_real", "status", "order_id", "created_at", "updated_at" }`.

```ruby
deferred = client.sale.create_deferred_order(filters: { geo_country: ["DE"] }, period: 30, price: "40.00")
```

Errors: `ApiError` 400 `No proxies available to order` (no pool at this price), `ValidationError`.
