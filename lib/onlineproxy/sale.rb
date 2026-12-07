# frozen_string_literal: true

module OnlineProxy
  # Catalog and purchases (`v1/sale`, `v1/deferred-orders`): `client.sale`.
  #
  # Purchases take `filters:` (a filter Hash, see ClientApi, `city_rotation: true` for city rotation only),
  # `period:` (days: 1, 7, 14, 30) and `price:` (a pool price String from `pools`).
  class Sale
    def initialize(request)
      @request = request
    end

    # Public price overview per country (no token needed).
    def catalog
      @request.call("GET", "v1/sale/catalog", auth: false)
    end

    # Country codes enabled for the catalog, sorted (no token needed). Not a list of countries in stock.
    def countries
      @request.call("GET", "v1/sale/countries", auth: false)["data"]
    end

    # Sale pools: one item per period, country, type and price, with the stock at that price.
    def pools(filter = nil, period: nil, city_rotation: nil)
      query = Normalize.filter(filter, rotation: false).merge(period: period, city_rotation: city_rotation)
      @request.call("GET", "v1/sale/pools", query: query)["data"]
    end

    # What `count` (1–10) purchases of the pool would get. `filters` needs `type:` as one String
    # ("private" or "shared").
    def offer(filters:, period:, price:, count:)
      given = filters.transform_keys(&:to_sym)
      wire = Normalize.filter(given.except(:type)).merge(type: given[:type])
      @request.call("GET", "v1/sale/offer", query: { filters: wire, period: period, price: price, count: count })
    end

    # Buys one proxy from the pool with this `period` and `price` (bonus balance first, then money). Showcase
    # purchase: `proxy_id` with `referrer_shop_id`. 400 "Insufficient funds." / "No proxies available to order".
    # Returns the order.
    def order_many(period:, price:, filters: nil, proxy_id: nil, referrer_shop_id: nil)
      body = { filters: body_filters(filters), period: period, price: price, proxy_id: proxy_id,
               referrer_shop_id: referrer_shop_id }.compact
      @request.call("POST", "v1/sale/order", body: body)["data"]
    end

    # Queues the purchase of `count` (2–10) proxies from one pool; bought by a background job.
    def batch_order(period:, price:, count:, filters: nil)
      body = { filters: body_filters(filters), period: period, price: price, count: count }.compact
      @request.call("POST", "v1/sale/batchOrder", body: body)["data"]
    end

    # E-mail notification once matching proxies are in stock (`period` nil = any). An identical open
    # subscription is returned as is.
    def subscribe(email:, filters: nil, period: nil)
      body = { filters: body_filters(filters), period: period, email: email }.compact
      @request.call("POST", "v1/sale/order/subscriptions", body: body)["data"]
    end

    # Your deferred orders (not paginated). `recent: true` — only those updated within the last 30 minutes.
    def deferred_orders(status: nil, recent: nil)
      @request.call("GET", "v1/deferred-orders", query: { status: status, recent: recent })["data"]
    end

    # Saves a purchase to run after a balance top-up that references it. No debit now.
    def create_deferred_order(period:, price:, filters: nil, proxy_id: nil, referrer_shop_id: nil)
      body = { filters: body_filters(filters), period: period, price: price, proxy_id: proxy_id,
               referrer_shop_id: referrer_shop_id }.compact
      @request.call("POST", "v1/deferred-orders", body: body)["data"]
    end

    private

    # `filters` for a JSON body: nil (omitted) when empty.
    def body_filters(filters)
      wire = Normalize.filter(filters)
      wire.empty? ? nil : wire
    end
  end
end
