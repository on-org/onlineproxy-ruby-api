# frozen_string_literal: true

require "json"
require "uri"
require_relative "../onlineproxy"
require_relative "mock/state"
require_relative "mock/handlers"

module OnlineProxy
  # In-process fake OnlineProxy API for tests: no network, no token, no money. Time stands still unless
  # `advance_clock` moves it. It is a transport (`call(method, url, headers, body, timeout)`, see NetHttpTransport)
  # that answers like the real backend; `mock.client` returns a normal OnlineProxy::Client wired to it. Control
  # helpers change stock, balance and time, queue failures and expose the state.
  #
  #   mock = OnlineProxy::MockOnlineProxy.new(balance: "10.00")
  #   client = mock.client
  #   tariff = client.client.tariffs(geo_country: ["DE"]).first
  #   proxy = client.client.order(filters: { geo_country: ["DE"] }, period: 1, price: tariff["price"])
  #   client.client.rotate(proxy["rotate_ip_url"])
  class MockOnlineProxy
    # Base URL of clients made by `client`. Never contacted: the mock answers in-process.
    BASE_URL = "https://mock.onlineproxy.invalid/api/"

    # api_key - token the mock accepts as "Authorization: Bearer <api_key>".
    # balance - starting balance, USD, a decimal String ("100.00").
    # offers  - what is on sale (Hashes with the Offer members); replaces the defaults (DE private, US shared).
    # clock   - start of the mock clock, a Time or an ISO-8601 String; default 2026-01-01T00:00:00Z.
    def initialize(api_key: "mock-key", balance: "100.00", offers: nil, clock: nil)
      @state = State.new(api_key: api_key, balance: balance, offers: offers, clock: clock)
    end

    # The mock itself is the transport: pass it as `transport:` when you build the client yourself. Any base URL works.
    def transport = self

    # A normal client wired to the mock. `api_key` defaults to the mock's token; override it to test a wrong one.
    # Takes the other Client options (`lang:`, `timeout:`) except `transport:`.
    def client(**options)
      Client.new(api_key: @state.api_key, base_url: BASE_URL, **options, transport: self)
    end

    # Set the balance, USD ("5.00").
    def set_balance(amount) # rubocop:disable Naming/AccessorMethodName -- control API name shared by every SDK
      cents = State.to_cents(amount)
      raise ArgumentError, "MockOnlineProxy: amount must be a decimal String, got #{amount.inspect}" if cents.nil?

      @state.balance = cents
    end

    # The balance, USD, as `client.balance` reports it ("97.50").
    def balance = State.from_cents(@state.balance)

    # Put an offer on sale: a Hash with the Offer members (`country:`, `type:`, `operator:`, `city:`, `protocol:`,
    # `prices:` period => "price", `stock:`, optional `region:`, `city_rotation:`).
    def add_offer(offer)
      @state.offers << State.offer(offer)
    end

    # Set the stock of the offer of `country` and `type`. Raises ArgumentError when there is none.
    def set_stock(country, type, count)
      offer = @state.offers.find { |o| o.country == country && o.type == type }
      raise ArgumentError, "MockOnlineProxy: no offer #{country}/#{type}" if offer.nil?

      offer.stock = count
    end

    # Move the clock forward: cooldowns run down and orders expire.
    def advance_clock(seconds)
      raise ArgumentError, "MockOnlineProxy: advance_clock needs seconds >= 0" unless seconds.is_a?(Numeric) && seconds >= 0

      @state.now += seconds.floor
    end

    # The order ends now: it moves to `proxies(expired: true)` and its operations answer 400.
    def expire(order_id)
      order = @state.orders[order_id]
      raise ArgumentError, "MockOnlineProxy: no order #{order_id}" if order.nil?

      order.stop_at = @state.now
    end

    # The next request (to `path` only, relative to `/api/`, e.g. "client/v1/order", when given) answers `status`
    # with `body`. Default bodies: {"message" => ...} per status, {message, errors: {}} for 422; 429 adds
    # `Retry-After: 60`. `fail_next(200, { "error" => "WARNING_LOW_BALANCE" })` reproduces the billing quirk.
    def fail_next(status, body = nil, path: nil)
      @state.failures << { status: status, body: body, path: path, transport: false }
    end

    # The next request (to `path` only, when given) fails at transport level: a non-JSON body with HTTP `status`.
    def fail_next_transport(status: 502, path: nil)
      @state.failures << { status: status, path: path, transport: true }
    end

    # Bought orders, oldest first (deep copies of MockOnlineProxy::Order).
    def orders = copy(@state.orders.values)

    # Every request received, in order: { method:, path:, query:, body:, headers: }. `path` is relative to `/api/`,
    # `query` has String keys (repeated `key[]` values become Arrays), `body` is the parsed JSON (nil without one),
    # `headers` have lowercase names. A copy.
    def requests = copy(@state.requests)

    # Back to the constructor's state: balance, offers, clock; no orders, logs or failures.
    def reset
      @state.reset
    end

    # The transport interface of OnlineProxy::Client: returns [status, headers, body].
    def call(method, url, headers, body, _timeout)
      uri = URI(url)
      at = uri.path.index("/api/")
      req = {
        method: method.to_s.upcase,
        path: at ? uri.path[(at + 5)..] : uri.path.delete_prefix("/"),
        query: parse_query(uri.query.to_s),
        body: body.is_a?(String) ? JSON.parse(body) : nil,
        headers: headers.to_h { |k, v| [k.to_s.downcase, v] }
      }
      @state.requests << req
      reply(respond(req))
    end

    def inspect
      "#<#{self.class.name} balance=#{balance} orders=#{@state.orders.size}>"
    end

    private

    def respond(req)
      failure = @state.take_failure(req[:path])
      if failure&.dig(:transport)
        return { status: failure[:status],
                 text: "<html><body>#{failure[:status]} Mock transport failure</body></html>" }
      end
      if failure
        return { status: failure[:status], json: failure[:body] || Handlers.default_body(failure[:status]),
                 headers: failure[:status] == 429 ? { "Retry-After" => "60" } : {} }
      end

      route(req)
    end

    def route(req)
      known = false
      Handlers::ROUTES.each do |route|
        match = route.pattern.match(req[:path]) or next
        known = true
        next unless route.verbs.include?(req[:method])
        if !route.public && req[:headers]["authorization"] != "Bearer #{@state.api_key}"
          return { status: 401, json: { "message" => "Unauthenticated." } }
        end

        return Handlers.dispatch(route, @state, req, match[1]&.to_i)
      end
      return { status: 405, json: { "message" => "The method is not supported for this route." } } if known

      { status: 404, text: "<html><body>404 Not Found</body></html>" }
    end

    def reply(answer)
      headers = answer.fetch(:headers, {}) || {}
      return [answer[:status], headers, ""] if answer[:status] == 204
      return [answer[:status], { "Content-Type" => "text/html" }.merge(headers), answer[:text].b] if answer.key?(:text)

      [answer[:status], { "Content-Type" => "application/json" }.merge(headers), JSON.generate(answer[:json]).b]
    end

    # Repeated `key[]` values become Arrays; other keys keep their last value.
    def parse_query(text)
      URI.decode_www_form(text).each_with_object({}) do |(key, value), out|
        out[key] = key.end_with?("[]") ? [*out[key], value] : value
      end
    end

    def copy(value) = Marshal.load(Marshal.dump(value))
  end
end
