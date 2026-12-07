# onlineproxy

[![Gem Version](https://badge.fury.io/rb/onlineproxy.svg)](https://rubygems.org/gems/onlineproxy)
[![CI](https://github.com/on-org/onlineproxy-ruby-api/actions/workflows/ci.yml/badge.svg)](https://github.com/on-org/onlineproxy-ruby-api/actions/workflows/ci.yml)

Ruby client for the [OnlineProxy](https://onlineproxy.io) API: buy mobile proxies, manage and rotate them.
Zero runtime dependencies (`Net::HTTP` + `JSON` from the standard library), Ruby 3.0+.

```bash
bundle add onlineproxy
```

```ruby
require "onlineproxy"

client = OnlineProxy::Client.new(api_key: ENV["ONLINEPROXY_KEY"])

balance = client.client.balance["balance"]
tariff = client.client.tariffs(geo_country: ["DE"]).first
if tariff
  proxy = client.client.order(filters: { geo_country: ["DE"] }, period: tariff["period"], price: tariff["price"])
  puts "balance #{balance} USD, proxy #{proxy["host"]}:#{proxy["port"]}"
  client.client.rotate(proxy["rotate_ip_url"]) if proxy["rotate_ip_url"]
end
```

## Testing

`OnlineProxy::MockOnlineProxy` is a built-in offline fake of the API: test your integration without network, token or money.
More in the [testing guide](https://on-org.github.io/onlineproxy-ruby-api/testing).

```ruby
require "onlineproxy"

mock = OnlineProxy::MockOnlineProxy.new(balance: "10.00")
client = mock.client

proxy = client.client.order(filters: { geo_country: ["DE"] }, period: 1, price: "2.50")
raise "wrong balance" unless mock.balance == "7.50"

url = proxy["rotate_ip_url"]
client.client.rotate(url)
begin
  client.client.rotate(url) # 120 s cooldown
  raise "expected a cooldown"
rescue OnlineProxy::RateLimitError => e
  raise "wrong retry_after" unless e.retry_after == 120
end
mock.advance_clock(120)
raise "rotation refused" unless client.client.rotate(url) == true
```

Documentation: **https://on-org.github.io/onlineproxy-ruby-api/** · Changes: [CHANGELOG.md](CHANGELOG.md) · License: Apache-2.0
