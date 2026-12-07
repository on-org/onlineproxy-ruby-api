# frozen_string_literal: true

require "test_helper"

# `client.orders` through a fake transport with the captures as answers.
class OrdersTest < Minitest::Test
  include ClientHelpers

  RECOVERY = {
    "id" => 7, "order_id" => 3122, "replace_allowed" => false, "state" => "new", "precheck" => nil, "reboot" => nil,
    "postcheck" => nil, "replace" => nil, "replace_changes" => nil, "status" => nil, "ticket_id" => nil, "available_in" => 0,
    "created_at" => "2026-12-07T11:59:44.000000Z", "updated_at" => "2026-12-07T11:59:44.000000Z"
  }.freeze

  def test_list_returns_the_whole_paginator
    body = fixture("get_api_v1_orders_buyer_200")
    client, t = fake_client([{ json: body }, { json: body }])
    page = client.orders.list
    assert_equal body, page
    assert_equal [3122, { "id" => 17_836, "hostname" => nil }, nil], page["data"][0].values_at("id", "proxy", "cashback")
    assert_nil page["links"]["next"]
    assert_equal "v1/orders/buyer", t.calls[0].path
    client.orders.list(from: "2026-12-01T00:00:00Z", to: "2026-12-31T00:00:00Z", page: 2)
    assert_equal [[], [%w[from 2026-12-01T00:00:00Z], %w[to 2026-12-31T00:00:00Z], %w[page 2]]], t.calls.map(&:query)
  end

  def test_update_prolong_period_nil_is_sent
    body = fixture("put_api_v1_orders_order_flow_200")
    client, t = fake_client([{ json: body }, { json: body }])
    assert_equal body["data"], client.orders.update(3122, rotate_ip_freq: 5, rotate_city_freq: 0, prolong_period: 7)
    assert_equal %w[PUT v1/orders/3122], [t.calls[0].http_method, t.calls[0].path]
    assert_equal({ "rotate_ip_freq" => 5, "rotate_city_freq" => 0, "prolong_period" => 7 }, t.calls[0].json_body)
    client.orders.update(3122, prolong_period: nil)
    assert_equal({ "prolong_period" => nil }, t.calls[1].json_body)
  end

  def test_rotate_returns_rotate_ip_available_in
    client, t = fake_client([{ status: 202, json: fixture("post_api_v1_orders_order_rotate_flow_202") }])
    assert_equal({ "rotate_ip_available_in" => 60 }, client.orders.rotate(3122))
    assert_equal %w[POST v1/orders/3122/rotate], [t.last.http_method, t.last.path]
  end

  def test_credentials_unwrapped_404_is_not_found_error
    client, t = fake_client([{ json: fixture("get_api_v1_orders_order_credentials_flow_200") },
                             { status: 404, json: fixture("get_api_v1_orders_order_credentials_404") }])
    assert_equal({ "protocol" => "socks5", "host" => "192.0.2.10", "port" => 28_630, "login" => "user123",
                   "password" => "pass123" },
                 client.orders.credentials(3122))
    assert_equal "v1/orders/3122/credentials", t.calls[0].path
    assert_raises(OnlineProxy::NotFoundError) { client.orders.credentials(1) }
  end

  def test_external_ip
    client, t = fake_client([{ json: { ip: "203.0.113.10" } }])
    assert_equal({ "ip" => "203.0.113.10" }, client.orders.external_ip(3122))
    assert_equal "v1/orders/3122/external-ip", t.last.path
  end

  def test_vpn_config_content_type_file_name_and_bytes
    headers = { "Content-Type" => "text/plain; charset=UTF-8", "Content-Disposition" => 'attachment; filename="config.ovpn"' }
    client, t = fake_client([{ raw: "client\ndev tun\n", headers: headers }])
    file = client.orders.vpn_config(3122)
    assert_equal "v1/orders/3122/vpn-config", t.last.path
    assert_equal "application/json", t.last.headers["Accept"]
    assert_instance_of OnlineProxy::VpnConfig, file
    assert_equal ["text/plain", "config.ovpn", "client\ndev tun\n"], [file.content_type, file.filename, file.bytes]
  end

  def test_vpn_config_a_zip_byte_for_byte_a_json_error_maps_as_usual
    zip = [0x50, 0x4b, 0x03, 0x04, 0xff, 0x00].pack("C*")
    client, = fake_client([
                            { raw: zip, headers: { "content-type" => "application/zip",
                                                   "content-disposition" => 'attachment; filename="ovpn-config.zip"' } },
                            { status: 404, json: fixture("get_api_v1_orders_order_vpn-config_404") }
                          ])
    file = client.orders.vpn_config(1)
    assert_equal ["application/zip", "ovpn-config.zip", zip, Encoding::BINARY],
                 [file.content_type, file.filename, file.bytes, file.bytes.encoding]
    error = assert_raises(OnlineProxy::NotFoundError) { client.orders.vpn_config(2) }
    assert_equal "Order not found.", error.message
  end

  def test_change_protocol
    change = { "id" => 1, "order_id" => 3122, "changes" => { "protocol" => { "from" => "socks5", "to" => "http" } },
               "created_at" => "x", "updated_at" => "x" }
    client, t = fake_client([{ status: 201, json: { data: change } }])
    assert_equal change, client.orders.change_protocol(3122, "http")
    assert_equal "v1/orders/3122/protocol-change", t.last.path
    assert_equal({ "protocol" => "http" }, t.last.json_body)
  end

  def test_recover
    client, t = fake_client([{ status: 201, json: { data: RECOVERY } }])
    assert_equal RECOVERY, client.orders.recover(3122, replace_allowed: false)
    assert_equal "v1/orders/3122/recover", t.last.path
    assert_equal({ "replace_allowed" => false }, t.last.json_body)
  end

  def test_recovery
    client, t = fake_client([{ json: { data: RECOVERY } }])
    assert_equal RECOVERY, client.orders.recovery(7)
    assert_equal %w[GET v1/proxy-recoveries/7], [t.last.http_method, t.last.path]
  end

  def test_feedback_422_from_the_capture
    fb = { "id" => 1, "order_id" => 3122, "rating" => true, "review" => "Works fine", "created_at" => "x", "updated_at" => "x" }
    client, t = fake_client([{ status: 201, json: { data: fb } },
                             { status: 422, json: fixture("post_api_v1_orders_order_feedback_flow_422") }])
    assert_equal fb, client.orders.feedback(3122, rating: true, review: "Works fine")
    assert_equal "v1/orders/3122/feedback", t.calls[0].path
    assert_equal({ "rating" => true, "review" => "Works fine" }, t.calls[0].json_body)
    error = assert_raises(OnlineProxy::ValidationError) { client.orders.feedback(3122) }
    assert_equal({ "rating" => ["The rating field must be true or false."] }, error.errors)
    assert_equal({}, t.calls[1].json_body)
  end
end
