# frozen_string_literal: true

require "time"

module OnlineProxy
  class MockOnlineProxy
    # What the mock sells: one offer per country and type. `prices` maps a period (days) to the price of one proxy
    # ("2.50"); `region` defaults to the city; `city_rotation` (server rotation within the city) defaults to true
    # for private, false for shared.
    Offer = Struct.new(:country, :type, :operator, :city, :region, :protocol, :prices, :stock, :city_rotation,
                       keyword_init: true)

    # A bought proxy (order) as the mock stores it. Times are seconds since the Unix epoch, `price` is in cents.
    # `periods` are the offer's periods (for `prolong_period`); `rotated_*_at` are the last rotations by token
    # (120 s window), by order (60 s) and of the city (180 s).
    Order = Struct.new(:id, :proxy_id, :country, :region, :city, :operator, :type, :protocol, :protocols, :login,
                       :password, :host, :port, :token, :city_rotation, :rotate_ip_freq, :rotate_city_freq,
                       :fingerprint, :price, :period, :periods, :prolong_period, :batch_order_id, :start_at, :stop_at,
                       :updated_at, :rotated_by_token_at, :rotated_by_order_at, :rotated_city_at, :protocol_changes,
                       keyword_init: true)

    # State of the mock backend: the single owner of everything the fake API remembers — balance, offers, orders
    # (= proxies) with their rotation times and fingerprints, recoveries, deferred orders, batch orders,
    # subscriptions, feedback, the failure queue, the request log, the id counter and the clock. Handlers read and
    # change it only through this object.
    #
    # Deterministic: ids, logins, ports and rotation tokens come from one counter; time is a fixed epoch moved only
    # by `advance_clock`. Money is kept in integer cents.
    class State
      USER_ID = 1
      PERIODS = [1, 7, 14, 30].freeze
      FINGERPRINTS = ["Windows 7", "Windows", "Linux", "MacOS X", "Android", "iOS (low speed!)"].freeze
      # 2026-01-01T00:00:00Z.
      EPOCH = 1_767_225_600

      DEFAULT_OFFERS = [
        { country: "DE", type: "private", operator: "Vodafone", city: "Berlin", region: "Land Berlin",
          protocol: %w[http socks5], prices: { 1 => "2.50", 7 => "12.00", 30 => "40.00" }, stock: 5 },
        { country: "US", type: "shared", operator: "Verizon", city: "New York", region: "New York",
          protocol: %w[http socks5], prices: { 1 => "0.90", 7 => "5.00", 30 => "18.00" }, stock: 5 }
      ].freeze

      # "2.50" → 250. Only plain decimals with at most 2 fraction digits; anything else is nil.
      def self.to_cents(money)
        return nil unless money.is_a?(String)

        m = /\A(-?)(\d+)(?:\.(\d{1,2}))?\z/.match(money) or return nil
        cents = (m[2].to_i * 100) + m[3].to_s.ljust(2, "0").to_i
        m[1].empty? ? cents : -cents
      end

      # 250 → "2.50".
      def self.from_cents(cents)
        format("%<sign>s%<units>d.%<cents>02d", sign: cents.negative? ? "-" : "", units: cents.abs / 100, cents: cents.abs % 100)
      end

      # `YYYY-MM-DDTHH:MM:SS.000000Z`, the form the backend sends.
      def self.iso(seconds) = Time.at(seconds).utc.strftime("%Y-%m-%dT%H:%M:%S.000000Z")

      # An offer from a Hash (symbol or string keys) or an Offer; prices keyed by Integer periods.
      def self.offer(value)
        h = value.to_h.transform_keys(&:to_sym)
        unknown = h.keys - Offer.members
        raise ArgumentError, "MockOnlineProxy: unknown offer key #{unknown.first.inspect}" unless unknown.empty?

        Offer.new(**h, protocol: Array(h[:protocol]).map(&:to_s),
                       prices: h.fetch(:prices, {}).to_h { |p, price| [Integer(p), price] })
      end

      attr_reader :api_key, :orders, :recoveries, :feedback, :deferred, :subscriptions, :protocol_changes,
                  :batches, :requests, :failures
      attr_accessor :balance, :offers, :now

      def initialize(api_key: "mock-key", balance: "100.00", offers: nil, clock: nil)
        @api_key = api_key
        @start_balance = State.to_cents(balance) or
          raise ArgumentError, "MockOnlineProxy: balance must be a decimal String, got #{balance.inspect}"
        @start_offers = (offers || DEFAULT_OFFERS).map { |o| State.offer(o) }
        @start_clock = clock.nil? ? EPOCH : parse_clock(clock)
        reset
      end

      def reset
        @balance = @start_balance
        @offers = @start_offers.map { |o| Marshal.load(Marshal.dump(o)) }
        @orders = {}
        @recoveries = {}
        @feedback = {}
        @deferred = []
        @subscriptions = []
        @protocol_changes = []
        @batches = {}
        @requests = []
        @failures = []
        @seq = 0
        @now = @start_clock
      end

      def next_id = @seq += 1

      # Remove and return the first queued failure that applies to `path`.
      def take_failure(path)
        index = @failures.index { |f| f[:path].nil? || f[:path] == path }
        index && @failures.delete_at(index)
      end

      # Whether the order is running now (started, not expired).
      def active?(order) = order.stop_at > @now

      # Whether the offer has server rotation within the city.
      def self.city_rotation?(offer) = offer.city_rotation.nil? ? offer.type == "private" : offer.city_rotation

      # Buy one proxy of `offer` for `period` at `price` cents: stock −1, balance −price.
      def buy(offer, period, price, protocol = nil, batch_order_id = nil)
        id = next_id
        offer.stock -= 1
        @balance -= price
        @orders[id] = Order.new(
          id: id, proxy_id: 10_000 + id, country: offer.country, region: offer.region || offer.city, city: offer.city,
          operator: offer.operator, type: offer.type, protocol: protocol || offer.protocol.first || "http",
          protocols: offer.protocol.dup, login: "user#{id}", password: "pass#{id}", host: "proxy#{id}.mock.invalid",
          port: 10_000 + id, token: "t#{id.to_s.rjust(63, "0")}", city_rotation: State.city_rotation?(offer),
          rotate_ip_freq: 0, rotate_city_freq: 0, fingerprint: nil, price: price, period: period,
          periods: PERIODS.select { |p| offer.prices.key?(p) }, prolong_period: nil, batch_order_id: batch_order_id,
          start_at: @now, stop_at: @now + (period * 86_400), updated_at: @now, rotated_by_token_at: nil,
          rotated_by_order_at: nil, rotated_city_at: nil, protocol_changes: 0
        )
      end

      private

      def parse_clock(clock)
        case clock
        when Time then clock.to_i
        when String then Time.iso8601(clock).to_i
        else raise ArgumentError
        end
      rescue ArgumentError
        raise ArgumentError, "MockOnlineProxy: invalid clock #{clock.inspect}"
      end
    end
  end
end
