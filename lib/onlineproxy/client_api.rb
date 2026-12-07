# frozen_string_literal: true

require "uri"

module OnlineProxy
  # Client API (`client/v1`): `client.client`.
  #
  # Filters are a Hash of lists: `{ geo_country: ["DE"], geo_region: [...], geo_city: [...], geo_operator: [...],
  # type: ["private"], protocol: ["http"] }`, plus `city_rotation: true` for purchases. Absent or empty = any.
  class ClientApi
    def initialize(request)
      @request = request
    end

    # Account balance in USD: {"balance" => "97.50"} (a decimal String; negative when below zero).
    def balance
      @request.call("GET", "client/v1/balance")
    end

    # Filter values of proxies available for purchase under `filter`. Lists are normalized to Arrays (the server
    # may send objects with numeric keys).
    def filters(filter = nil)
      res = @request.call("GET", "client/v1/filters", query: Normalize.filter(filter, rotation: false))
      %w[geo_country geo_region geo_city geo_operator type protocol].to_h { |key| [key, Normalize.list(res[key])] }
    end

    # Periods available under `filter` with their current minimum price: [{"period" => 7, "price" => "3.25"}].
    # `[]` when nothing is available.
    def tariffs(filter = nil)
      @request.call("GET", "client/v1/tariffs", query: Normalize.filter(filter, rotation: false))
    end

    # Buys one proxy and charges the balance. `price` (a String) must equal the current tariff price for `period`
    # and the same filters. Not idempotent. 400 (ApiError) when nothing matches, the price differs, or the
    # balance is low. Returns the proxy.
    def order(period:, price:, filters: nil)
      wire = Normalize.filter(filters)
      @request.call("POST", "client/v1/order", body: { filters: wire.empty? ? nil : wire, period: period, price: price }.compact)
    end

    # Your active proxies, or with `expired: true` the finished ones. No pagination, no guaranteed order.
    def proxies(expired: nil)
      @request.call("GET", "client/v1/proxies", query: { expired: expired })
    end

    # One proxy, in any state.
    def proxy(id)
      @request.call("GET", "client/v1/proxies/#{Normalize.path_id(id)}")
    end

    # Changes the automatic IP rotation (minutes, 0–60) / city rotation (hours: 0, 2, 8, 12, 24) frequency;
    # `0` disables it. Returns the updated proxy.
    def update_proxy(id, rotate_ip_freq: nil, rotate_city_freq: nil)
      @request.call("PUT", "client/v1/proxies/#{Normalize.path_id(id)}",
                    body: { rotate_ip_freq: rotate_ip_freq, rotate_city_freq: rotate_city_freq }.compact)
    end

    # Queues a change of the proxy server within the city (once per 180 s per proxy). Returns true.
    def rotate_city(id)
      @request.call("POST", "client/v1/proxies/#{Normalize.path_id(id)}/rotate-city")
      true
    end

    # TCP-fingerprint profiles of a private proxy and the current one: {"profiles" => [...], "current" => nil}.
    def fingerprint_profiles(id)
      @request.call("GET", "client/v1/proxies/#{Normalize.path_id(id)}/fingerprint-profiles")
    end

    # Sets the TCP-fingerprint profile (one of `fingerprint_profiles["profiles"]`), or resets it with nil.
    def set_fingerprint(id, value)
      @request.call("PUT", "client/v1/proxies/#{Normalize.path_id(id)}/fingerprint", body: { fingerprint: value })
      true
    end

    # Queues an IP rotation by the proxy's rotation token, once per 120 s per proxy. Pass the `token` of
    # `rotate_ip_url` or the whole `rotate_ip_url`. Sends no bearer token. Returns true.
    def rotate(token_or_url)
      token = token_or_url.to_s
      token = URI.decode_www_form(URI(token).query.to_s).to_h.fetch("token", "") if token.match?(%r{\Ahttps?://}i)
      @request.call("GET", "client/v1/rotate", query: { token: token }, auth: false)
      true
    end
  end
end
