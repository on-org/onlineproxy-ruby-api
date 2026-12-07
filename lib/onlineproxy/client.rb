# frozen_string_literal: true

require "json"
require "uri"
require "timeout"

module OnlineProxy
  DEFAULT_BASE_URL = "https://onlineproxy.io/api/"

  # A downloaded VPN configuration (`orders.vpn_config`): `content_type` is "text/plain" (.ovpn) or
  # "application/zip", `filename` comes from `Content-Disposition` (nil when absent), `bytes` is a binary String.
  VpnConfig = Struct.new(:content_type, :filename, :bytes, keyword_init: true)

  # OnlineProxy API client.
  #
  #   client = OnlineProxy::Client.new(api_key: ENV["ONLINEPROXY_KEY"])
  #   client.client.balance["balance"] # => "97.50"
  class Client
    DEFAULT_TIMEOUT = 30
    BODY_EXCERPT = 500
    USER_AGENT = "onlineproxy-ruby-api/#{VERSION}".freeze

    REASONS = {
      400 => "Bad Request", 401 => "Unauthorized", 403 => "Forbidden", 404 => "Not Found",
      422 => "Unprocessable Entity", 429 => "Too Many Requests", 456 => "Banned",
      500 => "Internal Server Error", 502 => "Bad Gateway", 503 => "Service Unavailable"
    }.freeze

    ERROR_CLASSES = {
      401 => AuthError, 403 => AuthError, 456 => BannedError, 404 => NotFoundError, 422 => ValidationError
    }.freeze

    # Client API (`client/v1`): balance, tariffs, buying one proxy, managing proxies, rotation.
    attr_reader :client
    # Catalog and purchases (`v1/sale`, `v1/deferred-orders`).
    attr_reader :sale
    # Bought orders (`v1/orders`, `v1/proxy-recoveries`).
    attr_reader :orders
    # Balances and configuration (`v1/user`, `v1/config`).
    attr_reader :account

    # api_key   - API token (`<id>|<secret>`), sent as "Authorization: Bearer <api_key>". Not needed for
    #             `client.rotate`, `sale.catalog`, `sale.countries`.
    # base_url  - API root; the client appends `client/v1/...` or `v1/...`. Trailing slash optional.
    # lang      - language of server messages (`lang` query parameter), sent only when set.
    # timeout   - per-request timeout, seconds (Numeric).
    # transport - object with `call(method, url, headers, body, timeout)`; see NetHttpTransport.
    def initialize(api_key: nil, base_url: DEFAULT_BASE_URL, lang: nil, timeout: DEFAULT_TIMEOUT,
                   transport: NetHttpTransport.new)
      @api_key = blank?(api_key) ? nil : api_key.to_s
      @base_url = base_url.end_with?("/") ? base_url : "#{base_url}/"
      @lang = blank?(lang) ? nil : lang.to_s
      @timeout = timeout
      @transport = transport

      request = method(:json)
      @client = ClientApi.new(request)
      @sale = Sale.new(request)
      @orders = Orders.new(request, method(:download))
      @account = Account.new(request)
    end

    def inspect
      "#<#{self.class.name} base_url=#{@base_url.inspect} lang=#{@lang.inspect}>"
    end

    private

    # The one request function the sections call. `path` is relative to `base_url` ("client/v1/balance").
    # Query values: nil/""/[] omitted, booleans 1/0, arrays `key[]=`, Hashes `key[sub]=`. `body` is sent as JSON.
    # `auth: false` sends no bearer token. Returns the parsed body, nil for 204.
    def json(method, path, query: {}, body: nil, auth: true)
      status, headers, bytes = send_request(method, path, query, body, auth)
      return nil if status == 204

      text = bytes.dup.force_encoding(Encoding::UTF_8)
      data = parse(status, text)
      raise error_for(status, headers, data) unless (200..299).cover?(status)

      # Billing quirk: HTTP 200 {"error": "Payment not found!"} instead of an error status.
      if data.is_a?(Hash) && data["error"].is_a?(String) && (data.keys - %w[error message]).empty?
        raise ApiError.new(status, data["error"], body: data)
      end

      data
    end

    # GET of a file answer (`vpn-config`): VpnConfig; a non-2xx JSON answer raises as usual.
    def download(path)
      status, headers, bytes = send_request("GET", path, {}, nil, true)
      raise error_for(status, headers, parse(status, bytes.dup.force_encoding(Encoding::UTF_8))) unless (200..299).cover?(status)

      disposition = headers["content-disposition"].to_s
      filename = disposition[/filename\*?=(?:UTF-8'')?"?([^";]+)"?/i, 1]
      content_type = headers.fetch("content-type", "application/octet-stream").split(";").first.strip
      VpnConfig.new(content_type: content_type, filename: filename, bytes: bytes.b)
    end

    def send_request(method, path, query, body, auth)
      url = "#{@base_url}#{path}"
      params = Normalize.query(query.merge(lang: @lang))
      url = "#{url}?#{params}" unless params.empty?
      headers = { "Accept" => "application/json", "User-Agent" => USER_AGENT }
      headers["Authorization"] = "Bearer #{@api_key}" if auth && @api_key
      unless body.nil?
        headers["Content-Type"] = "application/json"
        body = JSON.generate(body)
      end

      begin
        status, raw_headers, bytes = @transport.call(method, url, headers, body, @timeout)
      rescue ::Timeout::Error
        raise TransportError, "Request timed out after #{@timeout} s"
      rescue StandardError => e
        raise TransportError, "Network error: #{e.message}"
      end
      [status, raw_headers.to_h { |k, v| [k.to_s.downcase, v] }, bytes.to_s]
    end

    def parse(status, text)
      JSON.parse(text)
    rescue JSON::ParserError
      raise TransportError.new("HTTP #{status}: response is not JSON", status: status, body: text.scrub[0, BODY_EXCERPT])
    end

    # Non-2xx JSON answer → the error class of its status.
    def error_for(status, headers, data)
      body = data.is_a?(Hash) ? data : {}
      message = body["message"]
      message = REASONS.fetch(status, "HTTP #{status}") unless message.is_a?(String) && !message.empty?
      errors = body["errors"].is_a?(Hash) ? body["errors"] : {}
      return ERROR_CLASSES.fetch(status, ApiError).new(status, message, errors: errors, body: data) unless status == 429

      retry_after = headers["retry-after"].to_s.strip
      RateLimitError.new(status, message, errors: errors, body: data,
                                          retry_after: retry_after.match?(/\A\d+\z/) ? retry_after.to_i : nil)
    end

    def blank?(value)
      value.nil? || value == ""
    end
  end
end
