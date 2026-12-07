# frozen_string_literal: true

require "net/http"
require "uri"

module OnlineProxy
  # Default transport on stdlib Net::HTTP. Any object with the same `call` works (a fake in tests, a proxy setup).
  #
  # `call(method, url, headers, body, timeout)` returns `[status, headers, body]`: Integer status, response headers
  # as a Hash with lowercase names, the body as a binary String. It raises on network errors (`Timeout::Error` for
  # a timeout). `timeout` (seconds) applies to connect, read and write separately.
  class NetHttpTransport
    METHODS = { "GET" => Net::HTTP::Get, "POST" => Net::HTTP::Post, "PUT" => Net::HTTP::Put }.freeze

    # `start_options` go to `Net::HTTP.start`, e.g. `ca_file:`, `cert:`, `key:`. TLS is verified by default.
    def initialize(**start_options)
      @start_options = start_options
    end

    def call(method, url, headers, body, timeout)
      uri = URI(url)
      options = {
        use_ssl: uri.scheme == "https",
        open_timeout: timeout, read_timeout: timeout, write_timeout: timeout
      }.merge(@start_options)
      # Proxy from the environment (http_proxy / https_proxy / no_proxy), as Net::HTTP does by default.
      Net::HTTP.start(uri.host, uri.port, options) do |http|
        request = METHODS.fetch(method).new(uri, headers)
        request.body = body if body
        response = http.request(request)
        [response.code.to_i, response.each_header.to_h, response.body.to_s.b]
      end
    end
  end
end
