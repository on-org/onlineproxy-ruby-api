# frozen_string_literal: true

module OnlineProxy
  # Balances and configuration (`v1/user`, `v1/config`): `client.account`.
  class Account
    def initialize(request)
      @request = request
    end

    # Money and bonus balances: {"payment" => {...} | nil, "bonus" => {...} | nil}. The money amounts of
    # `payment` are JSON numbers here (the API's exception).
    def payment
      @request.call("GET", "v1/user/payment")["data"]
    end

    # Whether the balances cover `count` proxies at `price` (a String) each, and how the payment would be split.
    def check_balance(price, count)
      @request.call("GET", "v1/user/payment/check-balance", query: { price: price, count: count })["data"]
    end

    # Rental periods, days (deprecated by the server; prefer `sale.pools`).
    def periods
      @request.call("GET", "v1/config/periods")["data"]
    end

    # Service fee included in catalog prices: {"percent" => 30, "min" => "0.30"}.
    def fee
      @request.call("GET", "v1/config/fee")["data"]
    end
  end
end
