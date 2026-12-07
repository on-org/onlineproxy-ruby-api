# frozen_string_literal: true

require "test_helper"

# `client.client` (Client API) through a fake transport with the captures as answers.
class ClientApiTest < Minitest::Test
  include ClientHelpers

  def proxy_fixture = fixture("get_api_client_v1_proxies_order_flow_200")

  def test_balance_money_stays_a_string
    client, t = fake_client([{ json: fixture("get_api_client_v1_balance_200") }])
    assert_equal({ "balance" => "97.50" }, client.client.balance)
    assert_equal ["GET", "client/v1/balance"], [t.last.http_method, t.last.path]
  end

  def test_filters_lists_sent_as_objects_with_numeric_keys_become_arrays_in_order
    client, t = fake_client([{ json: fixture("get_api_client_v1_filters_200") }])
    filters = client.client.filters(geo_country: %w[US DE], type: ["private"])
    assert_equal "client/v1/filters", t.last.path
    assert_equal [["geo_country[]", "US"], ["geo_country[]", "DE"], ["type[]", "private"]], t.last.query
    assert_equal({
                   "geo_country" => %w[US DE GB],
                   "geo_region" => ["New York", "Land Berlin", "England"],
                   "geo_city" => [{ "geo_city" => "New York", "geo_country" => "US" },
                                  { "geo_city" => "Berlin", "geo_country" => "DE" },
                                  { "geo_city" => "London", "geo_country" => "GB" }],
                   "geo_operator" => [{ "geo_operator" => "Verizon", "geo_country" => "US" },
                                      { "geo_operator" => "Telekom", "geo_country" => "DE" },
                                      { "geo_operator" => "EE", "geo_country" => "GB" }],
                   "type" => %w[private shared],
                   "protocol" => %w[http socks5]
                 }, filters)
  end

  def test_filters_plain_arrays_and_nil_items_stay_as_they_are
    json = { "geo_country" => ["RU", nil], "geo_region" => [], "geo_city" => [], "geo_operator" => [], "type" => ["shared"],
             "protocol" => ["http"] }
    client, t = fake_client([{ json: json }])
    assert_equal json, client.client.filters
    assert_empty t.last.query
  end

  def test_tariffs_with_filters
    client, t = fake_client([{ json: fixture("get_api_client_v1_tariffs_200") }])
    tariffs = client.client.tariffs(geo_country: ["UA"], protocol: %w[http socks5])
    assert_equal({ "period" => 7, "price" => "3.25" }, tariffs[1])
    assert_equal [["geo_country[]", "UA"], ["protocol[]", "http"], ["protocol[]", "socks5"]], t.last.query
  end

  def test_order_posts_a_json_body_empty_filters_omitted
    client, t = fake_client([{ status: 201, json: proxy_fixture }, { status: 201, json: proxy_fixture }])
    proxy = client.client.order(filters: { geo_country: ["DE"], geo_city: [], type: ["private"], city_rotation: false },
                                period: 1, price: "2.50")
    assert_equal proxy_fixture, proxy
    call = t.calls[0]
    assert_equal ["POST", "client/v1/order", "application/json"], [call.http_method, call.path, call.headers["Content-Type"]]
    assert_equal({ "filters" => { "geo_country" => ["DE"], "type" => ["private"], "city_rotation" => false }, "period" => 1,
                   "price" => "2.50" }, call.json_body)
    client.client.order(period: 7, price: "12.00")
    assert_equal({ "period" => 7, "price" => "12.00" }, t.calls[1].json_body)
  end

  def test_proxies_expired_as_1_0_omitted_when_unset
    client, t = fake_client([{ json: fixture("get_api_client_v1_proxies_flow_200") },
                             { json: fixture("get_api_client_v1_proxies_200") },
                             { json: [] }])
    list = client.client.proxies
    assert_equal [3122, nil, true], list[0].values_at("id", "rotate_ip_freq_options", "private")
    assert_equal [], client.client.proxies(expired: true)
    client.client.proxies(expired: false)
    assert_equal [[], [%w[expired 1]], [%w[expired 0]]], t.calls.map(&:query)
  end

  def test_proxy_404_is_not_found_error
    client, t = fake_client([{ json: proxy_fixture }, { status: 404, json: fixture("get_api_client_v1_proxies_order_404") }])
    assert_equal proxy_fixture, client.client.proxy(3122)
    assert_equal "client/v1/proxies/3122", t.calls[0].path
    error = assert_raises(OnlineProxy::NotFoundError) { client.client.proxy(1) }
    assert_equal "Order not found.", error.message
  end

  def test_update_proxy_puts_the_freqs_422_carries_errors
    client, t = fake_client([{ json: fixture("put_api_client_v1_proxies_order_flow_200") },
                             { status: 422, json: fixture("put_api_client_v1_proxies_order_flow_422") }])
    assert_equal 3122, client.client.update_proxy(3122, rotate_ip_freq: 0, rotate_city_freq: 2)["id"]
    assert_equal "PUT", t.calls[0].http_method
    assert_equal({ "rotate_ip_freq" => 0, "rotate_city_freq" => 2 }, t.calls[0].json_body)
    error = assert_raises(OnlineProxy::ValidationError) { client.client.update_proxy(3122, rotate_ip_freq: 61) }
    assert_equal({ "rotate_ip_freq" => ["The rotate ip freq must not be greater than 60."] }, error.errors)
    assert_equal({ "rotate_ip_freq" => 61 }, t.calls[1].json_body)
  end

  def test_rotate_city_posts_without_a_body
    client, t = fake_client([{ status: 202, json: { message: "Proxy server within the city will be changed soon." } }])
    assert_equal true, client.client.rotate_city(3122)
    assert_equal ["POST", "client/v1/proxies/3122/rotate-city", nil], [t.last.http_method, t.last.path, t.last.body]
  end

  def test_fingerprint_profiles_a_shared_proxy_is_400
    client, t = fake_client([{ json: { profiles: ["Windows 7", "Linux"], current: nil } },
                             { status: 400, json: fixture("get_api_client_v1_proxies_order_fingerprint-profiles_flow_400") }])
    assert_equal({ "profiles" => ["Windows 7", "Linux"], "current" => nil }, client.client.fingerprint_profiles(5))
    assert_equal "client/v1/proxies/5/fingerprint-profiles", t.calls[0].path
    error = assert_raises(OnlineProxy::ApiError) { client.client.fingerprint_profiles(5) }
    assert_equal [400, "Provider doesn't support fingerprint."], [error.status, error.message]
  end

  def test_set_fingerprint_puts_the_value_or_null
    client, t = fake_client([{ status: 204 }, { status: 204 }])
    assert_equal true, client.client.set_fingerprint(5, "Linux")
    assert_equal true, client.client.set_fingerprint(5, nil)
    assert_equal([["PUT", "client/v1/proxies/5/fingerprint", { "fingerprint" => "Linux" }],
                  ["PUT", "client/v1/proxies/5/fingerprint", { "fingerprint" => nil }]],
                 t.calls.map { |c| [c.http_method, c.path, c.json_body] })
  end

  def test_rotate_by_token_without_a_bearer_token_accepts_rotate_ip_url
    token = "x" * 64
    client, t = fake_client([{ status: 202, json: fixture("get_api_client_v1_rotate_flow_202") },
                             { status: 202, json: fixture("get_api_client_v1_rotate_flow_202") },
                             { status: 422, json: fixture("get_api_client_v1_rotate_anon_422") }])
    assert_equal true, client.client.rotate(token)
    assert_equal true, client.client.rotate(proxy_fixture["rotate_ip_url"])
    t.calls.each do |call|
      assert_equal ["GET", "client/v1/rotate", [["token", token]]], [call.http_method, call.path, call.query]
      refute call.headers.key?("Authorization")
    end
    error = assert_raises(OnlineProxy::ValidationError) { client.client.rotate("") }
    assert_equal 422, error.status
    assert_empty t.calls[2].query
  end
end
