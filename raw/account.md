# Account

> Money and bonus balances, purchase check, rental periods and the service fee — client.account.

All methods can raise `AuthError`, `BannedError`, `RateLimitError` and `TransportError`.

## payment

Money and bonus balances.

```ruby
payment # => { "payment" => Hash | nil, "bonus" => Hash | nil }
```

`payment`: `{ "id", "id_user", "spent", "income_usd", "income_now", "created_at", "updated_at", "balance" }` — the amounts are JSON **numbers** here, unlike everywhere else. `bonus`: `{ "id", "user_id", "balance", "created_at", "updated_at" }` with `balance` a decimal String; `nil` until the first bonus. For the money balance as a String use [`client.balance`](/client#balance).

```ruby
balances = client.account.payment
```

## check_balance

Whether the balances cover `count` proxies at `price` each, and how the payment would be split (bonus balance first).

```ruby
check_balance(price, count) # => { "enough", "lack", "bonus_usage", "bonus_left", "bonus_credit", "balance_usage", "balance_left" }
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
        price
      </code>
    </td>
    
    <td>
      <code>
        String
      </code>
    </td>
    
    <td>
      Price of one proxy, USD.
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

Amounts are decimal Strings.

```ruby
check = client.account.check_balance("2.50", 3)
puts "short by #{check["lack"]} USD" unless check["enough"]
```

Errors: `ValidationError`, `ApiError` with `status` 200 for a billing error (`Payment not found!`).

## periods

Rental periods in days. Deprecated by the server: prefer [`sale.pools`](/sale#pools).

```ruby
periods # => [Integer]
```

```ruby
periods = client.account.periods # => [1, 7, 14, 30]
```

## fee

The service fee included in catalog prices: `percent` of the price, at least `min`. Purchases below `min` are refused.

```ruby
fee # => { "percent" => Numeric, "min" => String }
```

```ruby
fee = client.account.fee
```
