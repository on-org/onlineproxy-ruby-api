# frozen_string_literal: true

require "test_helper"

class ClientTest < Minitest::Test
  include ClientHelpers

  def test_version_matches_the_gemspec
    spec = Gem::Specification.load(File.expand_path("../onlineproxy.gemspec", __dir__))
    assert_equal OnlineProxy::VERSION, spec.version.to_s
  end

  def test_sends_the_token_as_bearer_accept_and_user_agent_no_lang_unless_set
    client, t = fake_client([{ json: fixture("get_api_client_v1_balance_200") }])
    client.client.balance
    call = t.last
    assert_equal "GET", call.http_method
    assert_equal "Bearer test-key", call.headers["Authorization"]
    assert_equal "application/json", call.headers["Accept"]
    assert_equal "onlineproxy-ruby-api/#{OnlineProxy::VERSION}", call.headers["User-Agent"]
    refute call.headers.key?("Content-Type")
    assert_empty call.query
    assert_equal 30, call.timeout
  end

  def test_applies_lang_timeout_and_a_base_url_without_trailing_slash
    client, t = fake_client([{ json: { balance: "1.00" } }], base_url: "https://api.test/api", lang: "ru", timeout: 2.5)
    client.client.balance
    assert_equal "https://api.test/api/client/v1/balance", t.last.url.split("?").first
    assert_equal [%w[lang ru]], t.last.query
    assert_in_delta 2.5, t.last.timeout
  end

  def test_sends_no_authorization_header_without_a_token
    client, t = fake_client([{ json: { balance: "1.00" } }], api_key: nil)
    client.client.balance
    refute t.last.headers.key?("Authorization")
  end

  def test_uses_onlineproxy_io_by_default
    t = FakeTransport.new([{ json: { balance: "1.00" } }])
    OnlineProxy::Client.new(api_key: "k", transport: t).client.balance
    assert_equal "https://onlineproxy.io/api/client/v1/balance", t.last.url
  end

  def test_inspect_does_not_leak_the_token
    client, = fake_client([])
    refute_includes client.inspect, "test-key"
  end

  def test_encodes_lists_with_brackets_booleans_as_1_0_and_nested_filters_omits_empty_values
    client, t = fake_client([{ json: { data: [] } }, { json: fixture("get_api_v1_sale_offer_200") }])
    client.sale.pools({ geo_country: %w[US DE], type: [], protocol: ["http"] }, city_rotation: false)
    assert_equal [["geo_country[]", "US"], ["geo_country[]", "DE"], ["protocol[]", "http"], %w[city_rotation 0]],
                 t.calls[0].query
    client.sale.offer(filters: { type: "shared", geo_country: ["US"], city_rotation: true }, period: 7, price: "1.50", count: 3)
    assert_equal [["filters[geo_country][]", "US"], ["filters[city_rotation]", "1"], ["filters[type]", "shared"],
                  %w[period 7], ["price", "1.50"], %w[count 3]], t.calls[1].query
  end

  def test_rejects_a_bad_path_id_or_an_unknown_filter_before_sending
    client, t = fake_client([])
    assert_raises(ArgumentError) { client.client.proxy(1.5) }
    assert_raises(ArgumentError) { client.orders.rotate(0) }
    assert_raises(ArgumentError) { client.client.tariffs(country: ["DE"]) }
    assert_raises(ArgumentError) { client.orders.update(1, prolong: 7) }
    assert_empty t.calls
  end

  def test_401_is_auth_error_with_the_server_message
    client, = fake_client([{ status: 401, json: fixture("get_api_client_v1_balance_anon_401") }])
    error = assert_raises(OnlineProxy::AuthError) { client.client.balance }
    assert_kind_of OnlineProxy::ApiError, error
    assert_kind_of OnlineProxy::Error, error
    assert_equal [401, "Unauthenticated.", {}, { "message" => "Unauthenticated." }],
                 [error.status, error.message, error.errors, error.body]
  end

  def test_403_is_auth_error
    client, = fake_client([{ status: 403, json: { message: "This action is unauthorized." } }])
    assert_raises(OnlineProxy::AuthError) { client.client.proxy(1) }
  end

  def test_404_is_not_found_error
    client, = fake_client([{ status: 404, json: fixture("get_api_v1_proxy-recoveries_proxy_recovery_404") }])
    error = assert_raises(OnlineProxy::NotFoundError) { client.orders.recovery(9) }
    assert_equal [404, "ProxyRecovery not found."], [error.status, error.message]
  end

  def test_422_is_validation_error_with_errors
    body = fixture("get_api_v1_sale_offer_422")
    client, = fake_client([{ status: 422, json: body }])
    error = assert_raises(OnlineProxy::ValidationError) do
      client.sale.offer(filters: { type: "shared" }, period: 1, price: "1.00", count: 1)
    end
    assert_equal 422, error.status
    assert_equal body["errors"], error.errors
    assert_equal ["The filters.type field is required."], error.errors["filters.type"]
  end

  def test_429_is_rate_limit_error_with_retry_after_nil_without_the_header
    client, = fake_client([
                            { status: 429, json: fixture("post_api_client_v1_rotate_flow_429"),
                              headers: { "Retry-After" => "120" } },
                            { status: 429, json: { message: "The limit of 25 active subscriptions has been reached" } }
                          ])
    first = assert_raises(OnlineProxy::RateLimitError) { client.client.rotate("t" * 64) }
    assert_equal [429, 120, "Too many attempts. Try again in 120 seconds."], [first.status, first.retry_after, first.message]
    second = assert_raises(OnlineProxy::RateLimitError) { client.sale.subscribe(email: "a@b.c") }
    assert_nil second.retry_after
  end

  def test_456_is_banned_error
    client, = fake_client([{ status: 456, json: { message: "Banned" } }])
    error = assert_raises(OnlineProxy::BannedError) { client.client.balance }
    assert_kind_of OnlineProxy::ApiError, error
    assert_equal [456, "Banned"], [error.status, error.message]
  end

  def test_400_and_500_are_api_error_a_body_without_message_gets_the_http_reason
    client, = fake_client([{ status: 400, json: fixture("get_api_client_v1_rotate_anon_400") }, { status: 500, json: {} }])
    first = assert_raises(OnlineProxy::ApiError) { client.client.rotate("t" * 64) }
    assert_equal OnlineProxy::ApiError, first.class
    assert_equal [400, "Proxy expired or doesn't exist."], [first.status, first.message]
    second = assert_raises(OnlineProxy::ApiError) { client.client.balance }
    assert_equal [500, "Internal Server Error"], [second.status, second.message]
  end

  def test_billing_quirk_http_200_error_is_api_error_with_status_200
    client, = fake_client([{ json: { error: "Payment not found!" } }, { json: { error: "WARNING_LOW_BALANCE" } }])
    error = assert_raises(OnlineProxy::ApiError) { client.sale.order_many(period: 1, price: "1.00") }
    assert_equal OnlineProxy::ApiError, error.class
    assert_equal [200, "Payment not found!", {}, { "error" => "Payment not found!" }],
                 [error.status, error.message, error.errors, error.body]
    error = assert_raises(OnlineProxy::ApiError) { client.account.check_balance("1.00", 1) }
    assert_equal [200, "WARNING_LOW_BALANCE"], [error.status, error.message]
  end

  def test_a_non_json_body_is_transport_error_with_status_and_a_500_char_excerpt
    html = "<html>#{"x" * 600}</html>"
    client, = fake_client([{ status: 502, raw: html }, { status: 200, raw: "<html>ok</html>" }])
    error = assert_raises(OnlineProxy::TransportError) { client.client.balance }
    assert_equal [502, html[0, 500]], [error.status, error.body]
    error = assert_raises(OnlineProxy::TransportError) { client.client.balance }
    assert_equal 200, error.status
  end

  def test_a_network_failure_is_transport_error_without_status
    client, = fake_client([Errno::ECONNRESET.new("peer")])
    error = assert_raises(OnlineProxy::TransportError) { client.client.balance }
    assert_nil error.status
    assert_equal "Network error: Connection reset by peer - peer", error.message
  end

  def test_a_request_timeout_is_transport_error
    client, = fake_client([Net::ReadTimeout.new])
    error = assert_raises(OnlineProxy::TransportError) { client.client.balance }
    assert_nil error.status
    assert_equal "Request timed out after 30 s", error.message
  end

  def test_204_has_no_body_to_parse
    client, t = fake_client([{ status: 204 }])
    assert client.client.set_fingerprint(5, nil)
    assert_equal "client/v1/proxies/5/fingerprint", t.last.path
  end
end
