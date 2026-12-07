# frozen_string_literal: true

require "test_helper"

# `client.sale` through a fake transport with the captures as answers.
class SaleTest < Minitest::Test
  include ClientHelpers

  SALE_FILTERS = { "geo_country" => ["DE"], "geo_region" => [], "geo_city" => [], "geo_operator" => [], "type" => ["private"],
                   "protocol" => [], "city_rotation" => false }.freeze

  def order_fixture = fixture("put_api_v1_orders_order_flow_200")["data"]

  def test_catalog_without_a_bearer_token_no_data_wrapper
    body = fixture("get_api_v1_sale_catalog_anon_200")
    client, t = fake_client([{ json: body }])
    catalog = client.sale.catalog
    assert_equal body, catalog
    assert_equal([1, 7, 30], catalog[0]["periods"].map { |p| p["period"] })
    assert_equal "v1/sale/catalog", t.last.path
    refute t.last.headers.key?("Authorization")
  end

  def test_countries_without_a_token_unwrapped
    client, t = fake_client([{ json: fixture("get_api_v1_sale_countries_anon_200") }])
    assert_equal %w[AD AE AF], client.sale.countries
    assert_equal "v1/sale/countries", t.last.path
    refute t.last.headers.key?("Authorization")
  end

  def test_pools_with_filters_period_and_city_rotation
    client, t = fake_client([{ json: fixture("get_api_v1_sale_pools_200") }])
    pools = client.sale.pools({ type: %w[shared private] }, period: 1, city_rotation: true)
    assert_equal({ "filters" => { "geo_country" => "US", "type" => "private" }, "count" => 2, "price" => "4.00", "period" => 1 },
                 pools[2])
    assert_equal "Bearer test-key", t.last.headers["Authorization"]
    assert_equal [["type[]", "shared"], ["type[]", "private"], %w[period 1], %w[city_rotation 1]], t.last.query
  end

  def test_offer_filters_nested_type_single
    client, t = fake_client([{ json: fixture("get_api_v1_sale_offer_200") }])
    offer = client.sale.offer(filters: { type: "shared", geo_city: ["Kyiv"] }, period: 7, price: "3.25", count: 1)
    assert_equal [["Kyiv"], { "configurable" => false, "freq" => [3] }, false], offer.values_at("geo_city", "rotate", "vpn")
    assert_equal "v1/sale/offer", t.last.path
    assert_equal [["filters[geo_city][]", "Kyiv"], ["filters[type]", "shared"], %w[period 7], ["price", "3.25"], %w[count 1]],
                 t.last.query
  end

  def test_order_many_unwrapped_order
    client, t = fake_client([{ status: 201, json: { data: order_fixture } }, { status: 201, json: { data: order_fixture } }])
    assert_equal order_fixture, client.sale.order_many(filters: { geo_country: ["DE"] }, period: 1, price: "2.50")
    assert_equal %w[POST v1/sale/order], [t.calls[0].http_method, t.calls[0].path]
    assert_equal({ "filters" => { "geo_country" => ["DE"] }, "period" => 1, "price" => "2.50" }, t.calls[0].json_body)
    client.sale.order_many(period: 7, price: "1.00", proxy_id: 9, referrer_shop_id: "shop1", filters: { type: ["private"] })
    assert_equal({ "filters" => { "type" => ["private"] }, "period" => 7, "price" => "1.00", "proxy_id" => 9,
                   "referrer_shop_id" => "shop1" }, t.calls[1].json_body)
  end

  def test_batch_order
    batch = { "id" => 4, "user_id" => 1, "filters" => SALE_FILTERS, "period" => 7, "price" => "12.00", "count" => 3,
              "status" => "new", "created_at" => "x", "updated_at" => "x" }
    client, t = fake_client([{ status: 201, json: { data: batch } }])
    assert_equal batch, client.sale.batch_order(filters: { geo_country: ["DE"] }, period: 7, price: "12.00", count: 3)
    assert_equal "v1/sale/batchOrder", t.last.path
    assert_equal({ "filters" => { "geo_country" => ["DE"] }, "period" => 7, "price" => "12.00", "count" => 3 }, t.last.json_body)
  end

  def test_subscribe
    sub = { "id" => 2, "user_id" => 1, "email" => "me@example.com", "filters" => SALE_FILTERS, "period" => nil,
            "check_at" => nil, "satisfied_at" => nil, "created_at" => "x", "updated_at" => "x" }
    client, t = fake_client([{ status: 201, json: { data: sub } }])
    assert_equal sub, client.sale.subscribe(filters: { geo_country: ["DE"] }, email: "me@example.com")
    assert_equal "v1/sale/order/subscriptions", t.last.path
    assert_equal({ "filters" => { "geo_country" => ["DE"] }, "email" => "me@example.com" }, t.last.json_body)
  end

  def test_deferred_orders_with_status_and_recent_1
    client, t = fake_client([{ json: fixture("get_api_v1_deferred-orders_200") }, { json: { data: [] } }])
    assert_equal [], client.sale.deferred_orders
    client.sale.deferred_orders(status: "pending", recent: true)
    assert_equal "v1/deferred-orders", t.calls[0].path
    assert_equal [[], [%w[status pending], %w[recent 1]]], t.calls.map(&:query)
  end

  def test_create_deferred_order
    deferred = { "id" => 3, "status" => "new", "price" => "2.50" }
    client, t = fake_client([{ status: 201, json: { data: deferred } }])
    assert_equal deferred, client.sale.create_deferred_order(period: 1, price: "2.50")
    assert_equal %w[POST v1/deferred-orders], [t.last.http_method, t.last.path]
    assert_equal({ "period" => 1, "price" => "2.50" }, t.last.json_body)
  end
end
