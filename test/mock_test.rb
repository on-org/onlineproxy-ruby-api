# frozen_string_literal: true

require "test_helper"

# MockOnlineProxy through the real client: every operation, every control helper, errors and cooldowns.
module MockHelpers
  Mock = OnlineProxy::MockOnlineProxy

  # A mock with one DE private proxy bought for a day.
  def with_proxy(**options)
    mock = Mock.new(**options)
    client = mock.client
    proxy = client.client.order(filters: { geo_country: ["DE"] }, period: 1, price: "2.50")
    [mock, client, proxy]
  end

  def buy_shared(client) = client.client.order(filters: { geo_country: ["US"] }, period: 1, price: "0.90")

  # The raw answer of the mock transport: [status, headers, parsed JSON body].
  def raw(mock, method, path, body = nil)
    status, headers, text = mock.transport.call(method, "https://x.test/api/#{path}", { "Authorization" => "Bearer mock-key" },
                                                body && JSON.generate(body), 30)
    [status, headers, JSON.parse(text)]
  end
end

class MockAuthTransportTest < Minitest::Test
  include MockHelpers

  def test_a_missing_or_wrong_token_is_401_unauthenticated
    mock = Mock.new
    ["nope", nil].each do |key|
      error = assert_raises(OnlineProxy::AuthError) { mock.client(api_key: key).client.balance }
      assert_equal [401, "Unauthenticated."], [error.status, error.message]
    end
  end

  def test_rotate_catalog_and_countries_need_no_token
    anon = Mock.new.client(api_key: nil)
    assert_equal 2, anon.sale.catalog.size
    assert_equal %w[DE US], anon.sale.countries
    assert_equal 400, assert_raises(OnlineProxy::ApiError) { anon.client.rotate("t" * 64) }.status
    assert_raises(OnlineProxy::AuthError) { anon.sale.pools }
  end

  def test_works_as_the_transport_of_a_client_built_by_hand_and_logs_requests
    mock = Mock.new(api_key: "k", balance: "5.00")
    client = OnlineProxy::Client.new(api_key: "k", lang: "de", transport: mock.transport)
    assert_equal({ "balance" => "5.00" }, client.client.balance)
    client.client.tariffs(geo_country: ["DE"])
    first, second = mock.requests
    assert_equal({ method: "GET", path: "client/v1/balance", query: { "lang" => "de" }, body: nil },
                 first.except(:headers))
    assert_equal ["Bearer k", "application/json"], first[:headers].values_at("authorization", "accept")
    assert_equal({ method: "GET", path: "client/v1/tariffs", query: { "geo_country[]" => ["DE"], "lang" => "de" }, body: nil },
                 second.except(:headers))
  end

  def test_an_unknown_route_is_a_non_json_404
    mock = Mock.new
    status, = mock.transport.call("GET", "https://x.test/api/nope", {}, nil, 30)
    assert_equal 404, status
    assert_raises(OnlineProxy::NotFoundError) { mock.client.orders.recovery(1) }
  end
end

class MockClientApiTest < Minitest::Test
  include MockHelpers

  def test_filters_geo_country_with_more_than_2_countries_comes_as_an_object_and_is_normalized
    mock = Mock.new
    client = mock.client
    assert_equal({
                   "geo_country" => %w[DE US], "geo_region" => ["Land Berlin", "New York"],
                   "geo_city" => [{ "geo_city" => "Berlin", "geo_country" => "DE" },
                                  { "geo_city" => "New York", "geo_country" => "US" }],
                   "geo_operator" => [{ "geo_operator" => "Vodafone", "geo_country" => "DE" },
                                      { "geo_operator" => "Verizon", "geo_country" => "US" }],
                   "type" => %w[private shared], "protocol" => %w[http socks5]
                 }, client.client.filters)
    mock.add_offer(country: "GB", type: "shared", operator: "EE", city: "London", protocol: ["http"], prices: { 1 => "1.00" },
                   stock: 1)
    assert_equal({ "0" => "DE", "2" => "US", "4" => "GB" }, raw(mock, "GET", "client/v1/filters")[2]["geo_country"])
    assert_equal %w[DE US GB], client.client.filters["geo_country"]
    assert_equal ["US"], client.client.filters(type: ["shared"], protocol: ["socks5"])["geo_country"]
    mock.set_stock("US", "shared", 0)
    assert_equal ["GB"], client.client.filters(type: ["shared"])["geo_country"]
  end

  def test_tariffs_minimum_price_per_period_among_matching_offers
    client = Mock.new.client
    assert_equal [{ "period" => 1, "price" => "0.90" }, { "period" => 7, "price" => "5.00" },
                  { "period" => 30, "price" => "18.00" }],
                 client.client.tariffs
    assert_equal [{ "period" => 1, "price" => "2.50" }, { "period" => 7, "price" => "12.00" },
                  { "period" => 30, "price" => "40.00" }],
                 client.client.tariffs(geo_country: ["DE"])
    assert_equal [], client.client.tariffs(geo_country: ["FR"])
  end

  def test_order_201_proxy_stock_and_balance_down_deterministic_token
    mock, client, proxy = with_proxy
    assert_equal({
                   "id" => 1, "login" => "user1", "password" => "pass1", "protocol" => "http", "host" => "proxy1.mock.invalid",
                   "port" => 10_001, "geo_country" => "DE", "geo_city" => "Berlin", "geo_operator" => "Vodafone",
                   "private" => true,
                   "rotate_ip_url" => "https://onlineproxy.io/api/client/v1/rotate?token=t#{"1".rjust(63, "0")}",
                   "rotate_ip_freq" => 0, "rotate_ip_freq_options" => nil, "city_rotation" => true, "rotate_city_freq" => 0,
                   "start_at" => "2026-01-01T00:00:00.000000Z", "stop_at" => "2026-01-02T00:00:00.000000Z"
                 }, proxy)
    assert_equal "97.50", mock.balance
    assert_equal({ "balance" => "97.50" }, client.client.balance)
    assert_equal 1, mock.orders.size
    socks = client.client.order(filters: { geo_country: ["US"], protocol: ["socks5"] }, period: 7, price: "5.00")
    assert_equal ["socks5", false, false], socks.values_at("protocol", "private", "city_rotation")
  end

  def test_order_422_for_bad_period_and_price_400_for_wrong_price_no_stock_or_low_balance
    mock = Mock.new(balance: "1.00")
    client = mock.client
    error = assert_raises(OnlineProxy::ValidationError) { client.client.order(period: 0, price: "1") }
    assert_equal({ "period" => ["The selected period is invalid."] }, error.errors)
    error = assert_raises(OnlineProxy::ValidationError) { client.client.order(period: nil, price: nil) }
    assert_equal "The period field is required. (and 1 more error)", error.message
    assert_equal %w[period price], error.errors.keys
    error = assert_raises(OnlineProxy::ApiError) { client.client.order(filters: { geo_country: ["DE"] }, period: 1, price: "2.40") }
    assert_equal [400, "No proxies available to order"], [error.status, error.message]
    error = assert_raises(OnlineProxy::ApiError) { client.client.order(filters: { geo_country: ["DE"] }, period: 1, price: "2.50") }
    assert_equal [400, "Low Balance"], [error.status, error.message]
    mock.set_balance("100.00")
    mock.set_stock("DE", "private", 0)
    error = assert_raises(OnlineProxy::ApiError) { client.client.order(filters: { geo_country: ["DE"] }, period: 1, price: "2.50") }
    assert_equal 400, error.status
  end

  def test_proxies_proxy_expire_advance_clock_active_vs_finished
    mock, client, proxy = with_proxy
    assert_equal([proxy["id"]], client.client.proxies.map { |p| p["id"] })
    assert_equal [], client.client.proxies(expired: true)
    mock.advance_clock(86_400)
    assert_equal [], client.client.proxies
    assert_equal([proxy["id"]], client.client.proxies(expired: true).map { |p| p["id"] })
    assert_equal proxy["id"], client.client.proxy(proxy["id"])["id"]
    error = assert_raises(OnlineProxy::NotFoundError) { client.client.proxy(99) }
    assert_equal "Order not found.", error.message

    second = client.client.order(filters: { geo_country: ["DE"] }, period: 1, price: "2.50")
    mock.expire(second["id"])
    assert_equal [], client.client.proxies
    assert_raises(ArgumentError) { mock.expire(99) }
  end

  def test_update_proxy_422_above_60_or_unsupported_city_rotation_400_when_expired
    mock, client, proxy = with_proxy
    updated = client.client.update_proxy(proxy["id"], rotate_ip_freq: 5, rotate_city_freq: 2)
    assert_equal [5, 2], updated.values_at("rotate_ip_freq", "rotate_city_freq")
    error = assert_raises(OnlineProxy::ValidationError) { client.client.update_proxy(proxy["id"], rotate_ip_freq: 61) }
    assert_equal({ "rotate_ip_freq" => ["The rotate ip freq must not be greater than 60."] }, error.errors)
    shared = buy_shared(client)
    assert_raises(OnlineProxy::ValidationError) { client.client.update_proxy(shared["id"], rotate_city_freq: 8) }
    mock.expire(proxy["id"])
    error = assert_raises(OnlineProxy::ApiError) { client.client.update_proxy(proxy["id"], rotate_ip_freq: 0) }
    assert_equal [400, "Proxy expired."], [error.status, error.message]
  end

  def test_rotate_city_202_then_429_with_retry_after_then_allowed_after_advance_clock
    mock, client, proxy = with_proxy
    assert_equal true, client.client.rotate_city(proxy["id"])
    mock.advance_clock(30)
    error = assert_raises(OnlineProxy::RateLimitError) { client.client.rotate_city(proxy["id"]) }
    assert_equal [150, "Too many attempts. Try again in 150 seconds."], [error.retry_after, error.message]
    mock.advance_clock(150)
    assert_equal true, client.client.rotate_city(proxy["id"])
    shared = buy_shared(client)
    assert_equal 400, assert_raises(OnlineProxy::ApiError) { client.client.rotate_city(shared["id"]) }.status
  end

  def test_fingerprint_profiles_set_reset_422_unknown_400_shared
    _, client, proxy = with_proxy
    profiles = client.client.fingerprint_profiles(proxy["id"])
    assert_nil profiles["current"]
    assert_includes profiles["profiles"], "Linux"
    assert_equal true, client.client.set_fingerprint(proxy["id"], "Linux")
    assert_equal "Linux", client.client.fingerprint_profiles(proxy["id"])["current"]
    error = assert_raises(OnlineProxy::ValidationError) { client.client.set_fingerprint(proxy["id"], "BeOS") }
    assert_equal({ "fingerprint" => ["Invalid fingerprint value."] }, error.errors)
    assert_equal true, client.client.set_fingerprint(proxy["id"], nil)
    assert_nil client.client.fingerprint_profiles(proxy["id"])["current"]
    shared = buy_shared(client)
    error = assert_raises(OnlineProxy::ApiError) { client.client.fingerprint_profiles(shared["id"]) }
    assert_equal [400, "Provider doesn't support fingerprint."], [error.status, error.message]
    assert_equal 400, assert_raises(OnlineProxy::ApiError) { client.client.set_fingerprint(shared["id"], nil) }.status
    assert_equal 422, assert_raises(OnlineProxy::ApiError) { client.client.set_fingerprint(shared["id"], "Linux") }.status
  end

  def test_rotate_by_token_202_429_within_120_s_400_unknown_or_expired_422_missing
    mock, client, proxy = with_proxy
    url = proxy["rotate_ip_url"]
    assert_equal true, client.client.rotate(url)
    refute mock.requests.last[:headers].key?("authorization")
    mock.advance_clock(119)
    error = assert_raises(OnlineProxy::RateLimitError) { client.client.rotate(url) }
    assert_equal [1, "Too many attempts. Try again in 1 seconds."], [error.retry_after, error.message]
    mock.advance_clock(1)
    assert_equal true, client.client.rotate(url)
    error = assert_raises(OnlineProxy::ApiError) { client.client.rotate("u" * 64) }
    assert_equal [400, "Proxy expired or doesn't exist."], [error.status, error.message]
    error = assert_raises(OnlineProxy::ValidationError) { client.client.rotate("") }
    assert_equal({ "token" => ["The token field is required."] }, error.errors)
    mock.expire(proxy["id"])
    mock.advance_clock(200)
    assert_equal 400, assert_raises(OnlineProxy::ApiError) { client.client.rotate(url) }.status
  end
end

class MockSaleTest < Minitest::Test
  include MockHelpers

  def test_catalog_shared_then_private_periods_1_7_30_nil_when_out_of_stock
    de, us = Mock.new.client.sale.catalog
    none = { "type" => "shared", "price" => nil }
    assert_equal({
                   "country" => "DE",
                   "types" => [none, { "type" => "private", "price" => "2.50" }],
                   "periods" => [
                     { "period" => 1, "types" => [none, { "type" => "private", "price" => "2.50" }] },
                     { "period" => 7, "types" => [none, { "type" => "private", "price" => "12.00" }] },
                     { "period" => 30, "types" => [none, { "type" => "private", "price" => "40.00" }] }
                   ]
                 }, de)
    assert_equal [{ "type" => "shared", "price" => "0.90" }, { "type" => "private", "price" => nil }], us["types"]
  end

  def test_pools_one_item_per_period_country_type_and_price_with_the_stock
    client = Mock.new.client
    assert_equal [{ "filters" => { "geo_country" => "DE", "type" => "private" }, "count" => 5, "price" => "12.00",
                    "period" => 7 }],
                 client.sale.pools({ geo_country: ["DE"] }, period: 7)
    assert_equal 6, client.sale.pools.size
    assert_equal 3, client.sale.pools(nil, city_rotation: true).size
  end

  def test_offer_400_when_the_stock_is_short_422_for_a_bad_count
    client = Mock.new.client
    assert_equal({ "geo_city" => ["Berlin"], "geo_operator" => ["Vodafone"],
                   "rotate" => { "configurable" => true, "freq" => nil },
                   "network" => ["4g"], "vpn" => false, "fingerprint_supported" => true },
                 client.sale.offer(filters: { type: "private" }, period: 1, price: "2.50", count: 5))
    error = assert_raises(OnlineProxy::ApiError) { client.sale.offer(filters: { type: "private" }, period: 1, price: "2.50", count: 6) }
    assert_equal 400, error.status
    error = assert_raises(OnlineProxy::ValidationError) do
      client.sale.offer(filters: { type: "private" }, period: 1, price: "2.50", count: 11)
    end
    assert error.errors.key?("count")
  end

  def test_order_many_at_the_pool_price_400_other_price_or_low_funds_422_showcase
    mock = Mock.new(balance: "3.00")
    client = mock.client
    order = client.sale.order_many(filters: { geo_country: ["DE"] }, period: 1, price: "2.50")
    assert_equal [1, "2.50", "0.75", "1.75", "IPv4", "Land Berlin", nil],
                 order.values_at("id", "price", "fee", "income", "ip_version", "geo_region", "batch_order_id")
    assert_equal "0.50", mock.balance
    error = assert_raises(OnlineProxy::ApiError) { client.sale.order_many(period: 1, price: "2.49") }
    assert_equal "No proxies available to order", error.message
    error = assert_raises(OnlineProxy::ApiError) { client.sale.order_many(period: 1, price: "2.50") }
    assert_equal "Insufficient funds.", error.message
    error = assert_raises(OnlineProxy::ValidationError) do
      client.sale.order_many(period: 1, price: "2.50", proxy_id: 1, referrer_shop_id: "x")
    end
    assert_equal({ "proxy_id" => ["The proxy_id is invalid."] }, error.errors)
  end

  def test_batch_order_all_or_nothing_created_orders_carry_batch_order_id
    mock = Mock.new
    client = mock.client
    batch = client.sale.batch_order(filters: { geo_country: ["US"] }, period: 1, price: "0.90", count: 3)
    assert_equal [1, 3, "new", "0.90"], batch.values_at("id", "count", "status", "price")
    assert_equal [["US"], [], false], batch["filters"].values_at("geo_country", "type", "city_rotation")
    assert_equal [1, 1, 1], mock.orders.map(&:batch_order_id)
    assert_equal "97.30", mock.balance
    assert_equal 400, assert_raises(OnlineProxy::ApiError) { client.sale.batch_order(period: 1, price: "0.90", count: 3) }.status
    assert_equal 3, mock.orders.size
    assert_equal([1, 1, 1], client.orders.list["data"].map { |o| o["batch_order_id"] })
  end

  def test_subscribe_201_identical_returned_400_while_in_stock_429_at_25
    mock = Mock.new
    client = mock.client
    error = assert_raises(OnlineProxy::ApiError) { client.sale.subscribe(filters: { geo_country: ["DE"] }, email: "me@example.com") }
    assert_equal [400, "Proxy in stock"], [error.status, error.message]
    mock.set_stock("DE", "private", 0)
    sub = client.sale.subscribe(filters: { geo_country: ["DE"] }, period: 7, email: "me@example.com")
    assert_equal ["me@example.com", 7, nil, ["DE"]],
                 [*sub.values_at("email", "period", "satisfied_at"), sub["filters"]["geo_country"]]
    assert_equal sub, client.sale.subscribe(filters: { geo_country: ["DE"] }, period: 7, email: "me@example.com")
    (1...25).each { |i| client.sale.subscribe(filters: { geo_country: ["DE"] }, email: "u#{i}@example.com") }
    error = assert_raises(OnlineProxy::RateLimitError) do
      client.sale.subscribe(filters: { geo_country: ["DE"] }, email: "last@example.com")
    end
    assert_nil error.retry_after
    assert_raises(OnlineProxy::ValidationError) { client.sale.subscribe(email: "not-an-email") }
  end

  def test_deferred_orders_create_without_debit_list_filter_by_status_and_recent
    mock = Mock.new(balance: "0.00")
    client = mock.client
    deferred = client.sale.create_deferred_order(filters: { geo_country: ["DE"] }, period: 1, price: "2.50")
    assert_equal ["new", "2.50", nil, ["DE"]],
                 [*deferred.values_at("status", "price", "order_id"), deferred["filters"]["geo_country"]]
    assert_equal "0.00", mock.balance
    assert_equal [deferred], client.sale.deferred_orders
    assert_equal [], client.sale.deferred_orders(status: "success")
    mock.advance_clock(31 * 60)
    assert_equal [], client.sale.deferred_orders(recent: true)
    assert_equal 400, assert_raises(OnlineProxy::ApiError) { client.sale.create_deferred_order(period: 1, price: "9.99") }.status
  end
end

class MockOrdersTest < Minitest::Test
  include MockHelpers

  def test_list_newest_first_15_per_page_links_and_meta_from_to_filter
    offer = { country: "DE", type: "private", operator: "O2", city: "Munich", protocol: ["http"], prices: { 1 => "1.00" },
              stock: 20 }
    mock = Mock.new(balance: "1000.00", offers: [offer])
    client = mock.client
    16.times do
      client.client.order(period: 1, price: "1.00")
      mock.advance_clock(60)
    end
    first = client.orders.list
    assert_equal [15, 16], [first["data"].size, first["data"][0]["id"]]
    assert_equal [1, 2, 1, 15, 16, 15], first["meta"].values_at("current_page", "last_page", "from", "to", "total", "per_page")
    assert_equal "https://onlineproxy.io/api/v1/orders/buyer?page=2", first["links"]["next"]
    assert_equal([1], client.orders.list(page: 2)["data"].map { |o| o["id"] })
    assert_equal [nil, nil], client.orders.list(page: 3)["meta"].values_at("from", "to")
    window = client.orders.list(from: "2026-01-01T00:01:00Z", to: "2026-01-01T00:02:00Z")
    assert_equal([3, 2], window["data"].map { |o| o["id"] })
  end

  def test_update_rotation_and_prolong_period_422_unavailable_period_400_when_expired
    mock, client, proxy = with_proxy
    assert_equal [10, 7],
                 client.orders.update(proxy["id"], rotate_ip_freq: 10, prolong_period: 7).values_at("rotate_ip_freq",
                                                                                                    "prolong_period")
    assert_nil client.orders.update(proxy["id"], prolong_period: nil)["prolong_period"]
    error = assert_raises(OnlineProxy::ValidationError) { client.orders.update(proxy["id"], prolong_period: 14) }
    assert_equal({ "prolong_period" => ["The selected renewal period is not available."] }, error.errors)
    mock.expire(proxy["id"])
    error = assert_raises(OnlineProxy::ApiError) { client.orders.update(proxy["id"]) }
    assert_equal [400, "Proxy expired."], [error.status, error.message]
  end

  def test_rotate_202_429_within_60_s_ip_rotated_at_set
    mock, client, proxy = with_proxy
    assert_equal({ "rotate_ip_available_in" => 60 }, client.orders.rotate(proxy["id"]))
    mock.advance_clock(59)
    assert_equal 1, assert_raises(OnlineProxy::RateLimitError) { client.orders.rotate(proxy["id"]) }.retry_after
    mock.advance_clock(1)
    assert_equal({ "rotate_ip_available_in" => 60 }, client.orders.rotate(proxy["id"]))
    assert_equal "2026-01-01T00:01:00.000000Z", client.orders.list["data"][0]["ip_rotated_at"]
  end

  def test_credentials_external_ip_and_vpn_config_400_once_expired
    mock, client, proxy = with_proxy
    id = proxy["id"]
    assert_equal({ "protocol" => "http", "host" => "proxy1.mock.invalid", "port" => 10_001, "login" => "user1",
                   "password" => "pass1" },
                 client.orders.credentials(id))
    assert_equal({ "ip" => "192.0.2.1" }, client.orders.external_ip(id))
    vpn = client.orders.vpn_config(id)
    assert_equal ["text/plain", "config.ovpn"], [vpn.content_type, vpn.filename]
    assert_includes vpn.bytes, "remote proxy1.mock.invalid"
    mock.expire(id)
    [-> { client.orders.credentials(id) }, -> { client.orders.external_ip(id) }, lambda {
      client.orders.vpn_config(id)
    }].each do |call|
      error = assert_raises(OnlineProxy::ApiError, &call)
      assert_equal [400, "Order is not on sale"], [error.status, error.message]
    end
    assert_raises(OnlineProxy::NotFoundError) { client.orders.vpn_config(99) }
  end

  def test_change_protocol_201_with_changes_422_same_protocol_400_after_two_changes
    _, client, proxy = with_proxy
    change = client.orders.change_protocol(proxy["id"], "socks5")
    assert_equal proxy["id"], change["order_id"]
    assert_equal({ "protocol" => { "from" => "http", "to" => "socks5" }, "port" => { "from" => 10_001, "to" => 20_001 } },
                 change["changes"])
    assert_equal ["socks5", 20_001], client.orders.credentials(proxy["id"]).values_at("protocol", "port")
    assert_raises(OnlineProxy::ValidationError) { client.orders.change_protocol(proxy["id"], "socks5") }
    client.orders.change_protocol(proxy["id"], "http")
    error = assert_raises(OnlineProxy::ApiError) { client.orders.change_protocol(proxy["id"], "socks5") }
    assert_equal [400, "Protocol change is not available."], [error.status, error.message]
  end

  def test_recover_and_recovery_success_at_once_400_shared_404_unknown
    _, client, proxy = with_proxy
    recovery = client.orders.recover(proxy["id"], replace_allowed: true)
    assert_equal [proxy["id"], true, "success", 0], recovery.values_at("order_id", "replace_allowed", "status", "available_in")
    assert_equal recovery, client.orders.recovery(recovery["id"])
    error = assert_raises(OnlineProxy::NotFoundError) { client.orders.recovery(999) }
    assert_equal "ProxyRecovery not found.", error.message
    shared = buy_shared(client)
    error = assert_raises(OnlineProxy::ApiError) { client.orders.recover(shared["id"], replace_allowed: false) }
    assert_equal [400, "Recovery is not supported."], [error.status, error.message]
  end

  def test_feedback_201_first_then_an_update_keeps_omitted_fields_422_short_review
    mock, client, proxy = with_proxy
    created = client.orders.feedback(proxy["id"], rating: true)
    assert_equal [proxy["id"], true, nil], created.values_at("order_id", "rating", "review")
    updated = client.orders.feedback(proxy["id"], review: "Works fine")
    assert_equal [created["id"], true, "Works fine"], updated.values_at("id", "rating", "review")
    assert_equal 200, raw(mock, "POST", "v1/orders/#{proxy["id"]}/feedback", { rating: false })[0]
    assert_equal 422, assert_raises(OnlineProxy::ApiError) { client.orders.feedback(proxy["id"], review: "no") }.status
  end
end

class MockAccountTest < Minitest::Test
  include MockHelpers

  def test_payment_check_balance_periods_fee
    _, client, = with_proxy
    payment = client.account.payment
    assert_equal [97.5, 2.5], payment["payment"].values_at("balance", "spent")
    assert_nil payment["bonus"]
    assert_equal({ "enough" => false, "lack" => "22.50", "bonus_usage" => "0.00", "bonus_left" => "0.00",
                   "bonus_credit" => "0.00",
                   "balance_usage" => "97.50", "balance_left" => "0.00" }, client.account.check_balance("40.00", 3))
    assert_equal [true, "2.00", "95.50"],
                 client.account.check_balance("1.00", 2).values_at("enough", "balance_usage", "balance_left")
    assert_raises(OnlineProxy::ValidationError) { client.account.check_balance("1.00", 11) }
    assert_equal [1, 7, 14, 30], client.account.periods
    assert_equal({ "percent" => 30, "min" => "0.30" }, client.account.fee)
  end
end

class MockControlTest < Minitest::Test
  include MockHelpers

  def test_fail_next_default_bodies_path_filter_429_retry_after_456_billing_200_error
    mock = Mock.new
    client = mock.client
    mock.fail_next(401)
    assert_equal "Unauthenticated.", assert_raises(OnlineProxy::AuthError) { client.client.balance }.message
    mock.fail_next(404)
    assert_raises(OnlineProxy::NotFoundError) { client.client.balance }
    mock.fail_next(422, { "message" => "Bad.", "errors" => { "period" => ["Bad."] } })
    assert_equal({ "period" => ["Bad."] }, assert_raises(OnlineProxy::ValidationError) { client.client.balance }.errors)
    mock.fail_next(429)
    error = assert_raises(OnlineProxy::RateLimitError) { client.client.balance }
    assert_equal [60, "Too Many Attempts."], [error.retry_after, error.message]
    mock.fail_next(456)
    assert_raises(OnlineProxy::BannedError) { client.client.balance }
    mock.fail_next(400, { "message" => "Nope" })
    error = assert_raises(OnlineProxy::ApiError) { client.client.balance }
    assert_equal [400, "Nope"], [error.status, error.message]

    mock.fail_next(200, { "error" => "WARNING_LOW_BALANCE" }, path: "v1/sale/order")
    assert_equal({ "balance" => "100.00" }, client.client.balance)
    error = assert_raises(OnlineProxy::ApiError) { client.sale.order_many(period: 1, price: "2.50") }
    assert_equal [OnlineProxy::ApiError, 200, "WARNING_LOW_BALANCE"], [error.class, error.status, error.message]
    assert_equal [], mock.orders
  end

  def test_fail_next_transport_a_non_json_body_once
    mock = Mock.new
    client = mock.client
    mock.fail_next_transport
    assert_equal 502, assert_raises(OnlineProxy::TransportError) { client.client.balance }.status
    mock.fail_next_transport(status: 503, path: "v1/config/fee")
    assert client.client.balance
    assert_equal 503, assert_raises(OnlineProxy::TransportError) { client.account.fee }.status
    assert client.account.fee
  end

  def test_set_balance_add_offer_set_stock_and_option_validation
    mock = Mock.new
    mock.set_balance("0.50")
    assert_equal "0.50", mock.balance
    assert_raises(ArgumentError) { mock.set_balance("1.234") }
    assert_raises(ArgumentError) { mock.set_stock("FR", "private", 1) }
    assert_raises(ArgumentError) { mock.advance_clock(-1) }
    assert_raises(ArgumentError) { Mock.new(balance: "x") }
    assert_raises(ArgumentError) { Mock.new(clock: "nope") }
    mock.add_offer(country: "FR", type: "shared", operator: "Orange", city: "Paris", protocol: ["http"],
                   prices: { 14 => "0.40" }, stock: 1)
    assert_equal [{ "period" => 14, "price" => "0.40" }], mock.client.client.tariffs(geo_country: ["FR"])
  end

  def test_clock_option_sets_the_start_reset_restores_the_constructor_state
    mock = Mock.new(clock: "2030-05-01T12:00:00Z")
    client = mock.client
    proxy = client.client.order(filters: { geo_country: ["DE"] }, period: 7, price: "12.00")
    assert_equal ["2030-05-01T12:00:00.000000Z", "2030-05-08T12:00:00.000000Z"], proxy.values_at("start_at", "stop_at")
    mock.advance_clock(100)
    mock.fail_next(500)
    mock.reset
    assert_equal [], mock.orders
    assert_equal [], mock.requests
    assert_equal "100.00", mock.balance
    assert_equal({ "balance" => "100.00" }, client.client.balance)
    again = client.client.order(filters: { geo_country: ["DE"] }, period: 7, price: "12.00")
    assert_equal [1, "2030-05-01T12:00:00.000000Z"], again.values_at("id", "start_at")
  end

  def test_orders_and_requests_return_copies
    mock, _, proxy = with_proxy
    copy = mock.orders.first
    copy.stop_at = 0
    assert_operator mock.orders.first.stop_at, :>, 0
    assert_equal proxy["id"], copy.id
    mock.requests.clear
    refute_empty mock.requests
  end
end
