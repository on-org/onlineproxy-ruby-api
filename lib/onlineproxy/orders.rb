# frozen_string_literal: true

module OnlineProxy
  # Bought orders (`v1/orders`, `v1/proxy-recoveries`): `client.orders`.
  class Orders
    UPDATE_KEYS = %i[rotate_ip_freq rotate_city_freq prolong_period].freeze

    def initialize(request, download)
      @request = request
      @download = download
    end

    # Your orders, newest first, 15 per page: the whole paginator {"data", "links", "meta"}. `from`/`to` (ISO-8601
    # Strings) filter by creation time, inclusive.
    def list(from: nil, to: nil, page: nil)
      @request.call("GET", "v1/orders/buyer", query: { from: from, to: to, page: page })
    end

    # Changes `rotate_ip_freq` (minutes, 0–60), `rotate_city_freq` (hours) and `prolong_period` (days; nil turns
    # auto-renewal off). Omitted keys keep their values. Returns the order.
    def update(id, **changes)
      unknown = changes.keys - UPDATE_KEYS
      raise ArgumentError, "unknown key #{unknown.first.inspect} (#{UPDATE_KEYS.join(", ")})" unless unknown.empty?

      @request.call("PUT", "v1/orders/#{Normalize.path_id(id)}", body: changes)["data"]
    end

    # Queues an IP rotation (once per 60 s per order): {"rotate_ip_available_in" => seconds}.
    def rotate(id)
      @request.call("POST", "v1/orders/#{Normalize.path_id(id)}/rotate")
    end

    # Current connection settings of an active order (10 requests per minute per user).
    def credentials(id)
      @request.call("GET", "v1/orders/#{Normalize.path_id(id)}/credentials")["data"]
    end

    # The IP address seen through the proxy (can take ~10 s): {"ip" => "203.0.113.10"}.
    def external_ip(id)
      @request.call("GET", "v1/orders/#{Normalize.path_id(id)}/external-ip")
    end

    # Downloads the OpenVPN configuration: OnlineProxy::VpnConfig, `.ovpn` (text/plain) or a zip.
    def vpn_config(id)
      @download.call("v1/orders/#{Normalize.path_id(id)}/vpn-config")
    end

    # Switches the proxy to another protocol ("http" or "socks5", at most twice per order). Apply the `to`
    # values of `changes`.
    def change_protocol(id, protocol)
      @request.call("POST", "v1/orders/#{Normalize.path_id(id)}/protocol-change", body: { protocol: protocol })["data"]
    end

    # Queues a recovery of a non-working private proxy. Poll it with `recovery(id)`.
    def recover(id, replace_allowed:)
      @request.call("POST", "v1/orders/#{Normalize.path_id(id)}/recover", body: { replace_allowed: replace_allowed })["data"]
    end

    # A recovery; poll until `status` is not nil.
    def recovery(recovery_id)
      @request.call("GET", "v1/proxy-recoveries/#{Normalize.path_id(recovery_id)}")["data"]
    end

    # Creates the order feedback (`rating` true/false, `review` 4–255 chars), or updates it (omitted fields keep
    # their values).
    def feedback(id, rating: nil, review: nil)
      @request.call("POST", "v1/orders/#{Normalize.path_id(id)}/feedback",
                    body: { rating: rating, review: review }.compact)["data"]
    end
  end
end
