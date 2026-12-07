# frozen_string_literal: true

require "test_helper"
require "socket"

# The stdlib transport against a one-shot HTTP server on 127.0.0.1 (no external host, no sleeps).
class NetHttpTransportTest < Minitest::Test
  def serve(status, body, headers = "Content-Type: application/json\r\n")
    server = TCPServer.new("127.0.0.1", 0)
    seen = Queue.new
    thread = Thread.new do
      socket = server.accept
      head = +""
      head << socket.gets until head.end_with?("\r\n\r\n")
      length = head[/^content-length:\s*(\d+)/i, 1].to_i
      seen << [head, socket.read(length)]
      socket.write("HTTP/1.1 #{status} X\r\n#{headers}Content-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n")
      socket.write(body)
      socket.close
    end
    yield "http://127.0.0.1:#{server.addr[1]}/api/", seen
  ensure
    thread&.join
    server&.close
  end

  def test_get_round_trip_through_the_client
    serve(200, '{"balance":"1.50"}') do |base, seen|
      client = OnlineProxy::Client.new(api_key: "k", base_url: base, lang: "en")
      assert_equal({ "balance" => "1.50" }, client.client.tariffs(geo_country: ["DE"]))
      head, = seen.pop
      assert_match %r{\AGET /api/client/v1/tariffs\?geo_country%5B%5D=DE&lang=en HTTP/1\.1}, head
      assert_match(/^authorization: Bearer k\r$/i, head)
      assert_match(%r{^user-agent: onlineproxy-ruby-api/#{OnlineProxy::VERSION}\r$}i, head)
    end
  end

  def test_put_sends_the_json_body
    serve(200, '{"id":3,"rotate_ip_freq":5}') do |base, seen|
      OnlineProxy::Client.new(api_key: "k", base_url: base).client.update_proxy(3, rotate_ip_freq: 5)
      head, body = seen.pop
      assert_match %r{\APUT /api/client/v1/proxies/3 HTTP/1\.1}, head
      assert_match(%r{^content-type: application/json\r$}i, head)
      assert_equal({ "rotate_ip_freq" => 5 }, JSON.parse(body))
    end
  end

  def test_returns_status_lowercase_headers_and_a_binary_body
    serve(429, '{"message":"привет"}', "Content-Type: application/json\r\nRetry-After: 7\r\n") do |base, _seen|
      status, headers, body = OnlineProxy::NetHttpTransport.new.call("GET", "#{base}x", {}, nil, 5)
      assert_equal [429, "7"], [status, headers["retry-after"]]
      assert_equal Encoding::BINARY, body.encoding
      assert_equal "привет", JSON.parse(body.force_encoding(Encoding::UTF_8))["message"]
    end
  end

  def test_the_client_maps_retry_after_from_a_real_response
    serve(429, '{"message":"Too many attempts."}', "Content-Type: application/json\r\nRetry-After: 7\r\n") do |base, _seen|
      error = assert_raises(OnlineProxy::RateLimitError) { OnlineProxy::Client.new(base_url: base).client.rotate("t" * 64) }
      assert_equal 7, error.retry_after
    end
  end
end
