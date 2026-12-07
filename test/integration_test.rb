# frozen_string_literal: true

# Opt-in integration test against a LOCAL backend, read-only calls only. Skipped unless both are set:
#   ONLINEPROXY_IT_BASE=http://onlinesim-mobile-proxy-reseller.test/api/  ONLINEPROXY_IT_KEY=<token>
# A non-local host is refused.

require "test_helper"
require "openssl"

class IntegrationReadOnlyTest < Minitest::Test
  BASE = ENV.fetch("ONLINEPROXY_IT_BASE", nil)
  KEY = ENV.fetch("ONLINEPROXY_IT_KEY", nil)
  ENABLED = !(BASE.nil? || BASE.empty? || KEY.nil? || KEY.empty?)

  if ENABLED
    host = URI(BASE).host.to_s
    unless host == "localhost" || host == "127.0.0.1" || host.end_with?(".test", ".localhost")
      raise "refusing non-local integration host #{host}"
    end
  end

  # Test-only transport: local backends use a self-signed certificate. Not the SDK default.
  INSECURE = OnlineProxy::NetHttpTransport.new(verify_mode: OpenSSL::SSL::VERIFY_NONE)

  def client
    @client ||= OnlineProxy::Client.new(api_key: KEY, base_url: BASE, transport: INSECURE)
  end

  def setup
    skip "set ONLINEPROXY_IT_BASE and ONLINEPROXY_IT_KEY" unless ENABLED
  end

  def test_client_balance
    assert_match(/\A-?\d+\.\d{2}\z/, client.client.balance["balance"])
  end

  def test_client_filters_every_list_is_an_array
    client.client.filters.each_value { |value| assert_kind_of Array, value }
  end

  def test_client_tariffs
    client.client.tariffs.each { |t| assert_match(/\A\d+\.\d{2}\z/, t["price"]) }
  end

  def test_client_proxies
    assert_kind_of Array, client.client.proxies
  end

  def test_orders_list
    assert_equal 15, client.orders.list["meta"]["per_page"]
  end

  def test_account_payment_periods_fee
    assert client.account.payment.key?("payment")
    assert_kind_of Array, client.account.periods
    assert_kind_of Numeric, client.account.fee["percent"]
  end

  def test_sale_catalog_and_countries_without_a_token
    anon = OnlineProxy::Client.new(base_url: BASE, transport: INSECURE)
    assert_kind_of Array, anon.sale.catalog
    assert_kind_of Array, anon.sale.countries
  end

  def test_a_wrong_token_is_auth_error
    bad = OnlineProxy::Client.new(api_key: "0|wrong", base_url: BASE, transport: INSECURE)
    assert_raises(OnlineProxy::AuthError) { bad.client.balance }
  end
end
