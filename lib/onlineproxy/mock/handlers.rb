# frozen_string_literal: true

require "time"

module OnlineProxy
  class MockOnlineProxy
    # The mock's routes: method + path (relative to `/api/`) → handler. A handler gets the state, the request and
    # the path ids and returns the HTTP answer the real backend would send: `{ status:, json: }` (or `text:` for a
    # file, `headers:` for extra headers; no body for 204). Shapes follow the OpenAPI specs and the live captures;
    # behaviour follows the backend facts of the SDK conventions. Auth, queued failures and unknown routes are the
    # transport's job (MockOnlineProxy#call), not the handlers'.
    module Handlers # rubocop:disable Metrics/ModuleLength -- one small function per operation; size follows the API
      module_function

      LIST_KEYS = %w[geo_country geo_region geo_city geo_operator type protocol].freeze
      CITY_FREQS = [0, 2, 8, 12, 24].freeze
      MIN_PRICE = 30
      FEE_PERCENT = 30
      PER_PAGE = 15
      MAX_SUBSCRIPTIONS = 25
      SITE = "https://onlineproxy.io/api/"
      BOOL_TRUE = %w[1 true on yes].freeze
      BOOL_ANY = [*BOOL_TRUE, "0", "false", "off", "no"].freeze
      # `rotate` of a shared offer: fixed intervals set by the provider.
      SHARED_ROTATE = { "configurable" => false, "freq" => [5, 10, 15] }.freeze
      DEFERRED_STATUSES = %w[new pending success missing low_balance failed expired].freeze

      # ----- replies -----

      def ok(json, status = 200) = { status: status, json: json }

      def failure(status, message, headers = {}) = { status: status, json: { "message" => message }, headers: headers }

      def not_found(model = "Order") = failure(404, "#{model} not found.")

      # 422 in Laravel's shape: `message` is the first error plus "(and N more errors)".
      def invalid(errors)
        all = errors.values.flatten
        more = all.size - 1
        message = all.first || "The given data was invalid."
        message = "#{message} (and #{more} more error#{"s" if more > 1})" if more.positive?
        { status: 422, json: { "message" => message, "errors" => errors } }
      end

      # 429 for a per-proxy cooldown: remaining seconds in the message and `Retry-After`; nil when allowed.
      def cooldown(state, last, window)
        return nil if last.nil? || state.now - last >= window

        left = window - (state.now - last)
        failure(429, "Too many attempts. Try again in #{left} seconds.", "Retry-After" => left.to_s)
      end

      # ----- request reading -----

      def body_of(req) = req[:body].is_a?(Hash) ? req[:body] : {}

      # Values of `key[]` in the query.
      def qlist(req, key) = Array(req[:query]["#{key}[]"])

      def qone(req, key)
        value = req[:query][key]
        value.is_a?(Array) ? value.first : value
      end

      def query_filter(req, prefix = nil)
        LIST_KEYS.each_with_object({}) do |k, f|
          values = qlist(req, prefix ? "#{prefix}[#{k}]" : k)
          f[k] = values unless values.empty?
        end
      end

      # `filters` of a JSON body: 422 errors when a list is not an array of strings.
      def body_filter(body, errors) # rubocop:disable Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        raw = body["filters"]
        return {} if raw.nil?

        unless raw.is_a?(Hash)
          errors["filters"] = ["The filters field must be an array."]
          return {}
        end

        f = {}
        LIST_KEYS.each do |k|
          v = raw[k]
          next if v.nil?

          if !v.is_a?(Array) || v.any? { |x| !x.is_a?(String) }
            errors["filters.#{k}"] = ["The filters.#{k} field must be an array."]
          elsif !v.empty?
            f[k] = v
          end
        end
        if raw.key?("city_rotation")
          v = raw["city_rotation"]
          if [true, false].include?(v) then f["city_rotation"] = v
          elsif BOOL_ANY.include?(v.to_s) then f["city_rotation"] = BOOL_TRUE.include?(v.to_s)
          else errors["filters.city_rotation"] = ["The filters.city_rotation field must be true or false."]
          end
        end
        f
      end

      # Laravel's `integer` + `in` rule on a body or query value.
      def int_in(value, allowed)
        n = case value
            when Integer then value
            when String then value.match?(/\A-?\d+\z/) ? value.to_i : nil
            end
        n && allowed.include?(n) ? n : nil
      end

      # A money string from the body (a JSON number is rejected) or the query: positive, ≤ 999999.99, cents.
      def price(value, errors)
        if value.nil? || value == ""
          errors["price"] = ["The price field is required."]
          return 0
        end
        cents = value.is_a?(String) && value.match?(/\A\d+(\.\d{1,2})?\z/) ? State.to_cents(value) : nil
        if cents.nil? || cents <= 0 || cents > 99_999_999
          errors["price"] = ["The price field format is invalid."]
          return 0
        end
        cents
      end

      def period(value, errors, required: true)
        if value.nil? || value == ""
          errors["period"] = ["The period field is required."] if required
          return nil
        end
        p = int_in(value, State::PERIODS)
        errors["period"] = ["The selected period is invalid."] if p.nil?
        p
      end

      # ----- catalog -----

      def matches?(offer, f) # rubocop:disable Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        has = ->(list, value) { list.nil? || list.empty? || list.include?(value) }
        has.call(f["geo_country"], offer.country) &&
          has.call(f["geo_region"], offer.region || offer.city) &&
          has.call(f["geo_city"], offer.city) &&
          has.call(f["geo_operator"], offer.operator) &&
          has.call(f["type"], offer.type) &&
          (f["protocol"].nil? || f["protocol"].empty? || (offer.protocol & f["protocol"]).any?) &&
          (!f["city_rotation"] || State.city_rotation?(offer))
      end

      def in_stock(state, f) = state.offers.select { |o| o.stock.positive? && matches?(o, f) }

      def offer_price(offer, period) = State.to_cents(offer.prices[period])

      # Minimum price of `period` among `offers`, cents; nil when none sells it.
      def min_price(offers, period) = offers.filter_map { |o| offer_price(o, period) }.min

      # The protocol a purchase gets: the first one of the offer the filter allows.
      def pick_protocol(offer, f)
        offer.protocol.find { |p| f["protocol"].nil? || f["protocol"].empty? || f["protocol"].include?(p) } ||
          offer.protocol.first || "http"
      end

      def sale_filters(f)
        LIST_KEYS.to_h { |k| [k, f[k] || []] }.merge("city_rotation" => f["city_rotation"] || false)
      end

      # ----- views -----

      def proxy_view(o)
        {
          "id" => o.id, "login" => o.login, "password" => o.password, "protocol" => o.protocol, "host" => o.host,
          "port" => o.port, "geo_country" => o.country, "geo_city" => o.city, "geo_operator" => o.operator,
          "private" => o.type == "private", "rotate_ip_url" => "#{SITE}client/v1/rotate?token=#{o.token}",
          "rotate_ip_freq" => o.rotate_ip_freq, "rotate_ip_freq_options" => nil, "city_rotation" => o.city_rotation,
          "rotate_city_freq" => o.rotate_city_freq, "start_at" => State.iso(o.start_at), "stop_at" => State.iso(o.stop_at)
        }
      end

      def order_view(o) # rubocop:disable Metrics/AbcSize -- one flat Hash of the OrderResource fields
        fee = [MIN_PRICE, (o.price * FEE_PERCENT / 100.0).round].max
        rotated_at = [o.rotated_by_token_at, o.rotated_by_order_at].compact.max
        {
          "id" => o.id, "proxy_id" => o.proxy_id, "user_id" => State::USER_ID, "login" => o.login,
          "password" => o.password, "protocol" => o.protocol, "host" => o.host, "port" => o.port, "ip_version" => "IPv4",
          "private" => o.type == "private", "geo_country" => o.country, "geo_region" => o.region, "geo_city" => o.city,
          "geo_operator" => o.operator, "rotate_ip_token" => o.token, "rotate_ip_freq" => o.rotate_ip_freq,
          "ip_rotated_at" => rotated_at && State.iso(rotated_at), "city_rotation" => o.city_rotation,
          "rotate_city_freq" => o.rotate_city_freq, "city_rotated_at" => o.rotated_city_at && State.iso(o.rotated_city_at),
          "credentials_changed_at" => nil, "credentials_change_seen_at" => nil, "fingerprint" => o.fingerprint,
          "price" => State.from_cents(o.price), "fee" => State.from_cents(fee), "income" => State.from_cents(o.price - fee),
          "bonus" => nil, "prolong_period" => o.prolong_period, "prolong_status" => nil, "prolong_order_id" => nil,
          "period" => o.period, "batch_order_id" => o.batch_order_id, "stop_at" => State.iso(o.stop_at),
          "created_at" => State.iso(o.start_at), "updated_at" => State.iso(o.updated_at)
        }
      end

      def buyer_order_view(o)
        order_view(o).merge("proxy" => { "id" => o.proxy_id, "hostname" => nil }, "cashback" => nil,
                            "debit_bonus_transaction" => nil, "credit_bonus_transaction" => nil)
      end

      # ----- client API -----

      def balance(state, _req) = ok("balance" => State.from_cents(state.balance))

      def filters(state, req)
        offers = in_stock(state, query_filter(req))
        countries = offers.map(&:country).uniq
        # The backend de-duplicates with array_unique and keeps the keys: reproduce the object form for > 2 countries.
        geo_country = countries.size > 2 ? countries.each_with_index.to_h { |c, i| [(i * 2).to_s, c] } : countries
        ok(
          "geo_country" => geo_country,
          "geo_region" => offers.map { |o| o.region || o.city }.uniq,
          "geo_city" => offers.map { |o| { "geo_city" => o.city, "geo_country" => o.country } }.uniq,
          "geo_operator" => offers.map { |o| { "geo_operator" => o.operator, "geo_country" => o.country } }.uniq,
          "type" => offers.map(&:type).uniq,
          "protocol" => offers.flat_map(&:protocol).uniq
        )
      end

      def tariffs(state, req)
        offers = in_stock(state, query_filter(req))
        ok(State::PERIODS.filter_map do |p|
          cents = min_price(offers, p)
          cents && { "period" => p, "price" => State.from_cents(cents) }
        end)
      end

      def order(state, req)
        body = body_of(req)
        errors = {}
        f = body_filter(body, errors)
        p = period(body["period"], errors)
        cents = price(body["price"], errors)
        return invalid(errors) unless errors.empty?

        offers = in_stock(state, f)
        min = min_price(offers, p)
        offer = offers.find { |o| offer_price(o, p) == min }
        return failure(400, "No proxies available to order") if offer.nil? || min != cents
        return failure(400, "Low Balance") if state.balance < cents

        ok(proxy_view(state.buy(offer, p, cents, pick_protocol(offer, f))), 201)
      end

      def proxies(state, req)
        expired = qone(req, "expired")
        return invalid("expired" => ["The selected expired is invalid."]) unless [nil, "0", "1"].include?(expired)

        ok(state.orders.values.select { |o| expired == "1" ? !state.active?(o) : state.active?(o) }.map { |o| proxy_view(o) })
      end

      def proxy(_state, _req, o) = ok(proxy_view(o))

      def update_freqs(o, body, errors) # rubocop:disable Metrics/PerceivedComplexity
        if body.key?("rotate_ip_freq")
          freq = body["rotate_ip_freq"]
          if !freq.is_a?(Integer) then errors["rotate_ip_freq"] = ["The rotate ip freq field must be an integer."]
          elsif freq > 60 then errors["rotate_ip_freq"] = ["The rotate ip freq must not be greater than 60."]
          elsif freq.negative? then errors["rotate_ip_freq"] = ["The rotate ip freq must be at least 0."]
          end
        end
        return unless body.key?("rotate_city_freq")

        city = body["rotate_city_freq"]
        if int_in(city, CITY_FREQS).nil?
          errors["rotate_city_freq"] = ["The selected rotate city freq is invalid."]
        elsif city.to_i != 0 && !o.city_rotation
          errors["rotate_city_freq"] = ["Proxy does not support server rotation within the city."]
        end
      end

      def apply_freqs(state, o, body)
        o.rotate_ip_freq = body["rotate_ip_freq"].to_i if body.key?("rotate_ip_freq")
        o.rotate_city_freq = body["rotate_city_freq"].to_i if body.key?("rotate_city_freq")
        o.updated_at = state.now
      end

      def update_proxy(state, req, o)
        body = body_of(req)
        errors = {}
        update_freqs(o, body, errors)
        return invalid(errors) unless errors.empty?
        return failure(400, "Proxy expired.") unless state.active?(o)

        apply_freqs(state, o, body)
        ok(proxy_view(o))
      end

      def rotate_city(state, _req, o)
        return failure(400, "Proxy does not support server rotation within the city.") unless o.city_rotation
        return failure(400, "Order is not on sale") unless state.active?(o)

        wait = cooldown(state, o.rotated_city_at, 180)
        return wait if wait

        o.rotated_city_at = state.now
        ok({ "message" => "Proxy server within the city will be changed soon." }, 202)
      end

      def fingerprint_profiles(_state, _req, o)
        return failure(400, "Provider doesn't support fingerprint.") unless o.type == "private"

        ok("profiles" => State::FINGERPRINTS.dup, "current" => o.fingerprint)
      end

      def set_fingerprint(state, req, o)
        body = body_of(req)
        return invalid("fingerprint" => ["The fingerprint field must be present."]) unless body.key?("fingerprint")

        value = body["fingerprint"]
        unless o.type == "private"
          message = "Provider doesn't support fingerprint."
          return value.nil? ? failure(400, message) : invalid("fingerprint" => [message])
        end
        return invalid("fingerprint" => ["Invalid fingerprint value."]) unless value.nil? || State::FINGERPRINTS.include?(value)
        return failure(400, "Order is not on sale") unless state.active?(o)

        o.fingerprint = value
        o.updated_at = state.now
        { status: 204 }
      end

      def rotate_by_token(state, req)
        from_body = body_of(req)["token"]
        token = from_body.nil? ? qone(req, "token") : from_body
        return invalid("token" => ["The token field is required."]) if token.nil? || token == ""
        return invalid("token" => ["The token field must be a string."]) unless token.is_a?(String)
        return invalid("token" => ["The token field must be 64 characters."]) unless token.size == 64

        o = state.orders.values.find { |x| x.token == token }
        return failure(400, "Proxy expired or doesn't exist.") if o.nil? || !state.active?(o)

        wait = cooldown(state, o.rotated_by_token_at, 120)
        return wait if wait

        o.rotated_by_token_at = state.now
        ok({ "message" => "Proxy IP-address will be rotated soon." }, 202)
      end

      # ----- sale -----

      def catalog(state, _req) # rubocop:disable Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        types = %w[shared private]
        price_of = lambda do |country, type, periods|
          offers = state.offers.select { |o| o.country == country && o.type == type && o.stock.positive? }
          min = periods.filter_map { |p| min_price(offers, p) }.min
          min && State.from_cents(min)
        end
        ok(state.offers.map(&:country).uniq.map do |country|
          {
            "country" => country,
            "types" => types.map { |type| { "type" => type, "price" => price_of.call(country, type, [1, 7, 30]) } },
            "periods" => [1, 7, 30].map do |p|
              { "period" => p, "types" => types.map { |type| { "type" => type, "price" => price_of.call(country, type, [p]) } } }
            end
          }
        end)
      end

      def countries(state, _req) = ok("data" => state.offers.map(&:country).uniq.sort)

      def pools(state, req) # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        errors = {}
        p = period(qone(req, "period"), errors, required: false)
        rotation = qone(req, "city_rotation")
        unless rotation.nil? || BOOL_ANY.include?(rotation)
          errors["city_rotation"] =
            ["The city rotation field must be true or false."]
        end
        return invalid(errors) unless errors.empty?

        f = query_filter(req).merge("city_rotation" => !rotation.nil? && BOOL_TRUE.include?(rotation))
        items = []
        (p.nil? ? State::PERIODS : [p]).each do |per|
          in_stock(state, f).each do |o|
            cents = offer_price(o, per) or next
            same = items.find do |i|
              i["period"] == per && i["filters"]["geo_country"] == o.country && i["filters"]["type"] == o.type &&
                i["price"] == State.from_cents(cents)
            end
            if same
              same["count"] += o.stock
            else
              items << { "filters" => { "geo_country" => o.country, "type" => o.type }, "count" => o.stock,
                         "price" => State.from_cents(cents), "period" => per }
            end
          end
        end
        ok("data" => items)
      end

      # In-stock offers of the pool with exactly `cents` for `period`, and their total stock.
      def pool(state, f, period, cents)
        offers = in_stock(state, f).select { |o| offer_price(o, period) == cents }
        [offers, offers.sum(&:stock)]
      end

      def count(raw, allowed, errors)
        if raw.nil?
          errors["count"] = ["The count field is required."]
          return nil
        end
        n = int_in(raw, allowed)
        errors["count"] = ["The count field must be between #{allowed.first} and #{allowed.last}."] if n.nil?
        n
      end

      def offer(state, req) # rubocop:disable Metrics/PerceivedComplexity
        errors = {}
        type = qone(req, "filters[type]")
        if type.nil? || type.empty? then errors["filters.type"] = ["The filters.type field is required."]
        elsif !%w[private shared].include?(type) then errors["filters.type"] = ["The selected filters.type is invalid."]
        end
        p = period(qone(req, "period"), errors)
        cents = price(qone(req, "price"), errors)
        n = count(qone(req, "count"), (1..10).to_a, errors)
        return invalid(errors) unless errors.empty?

        rotation = qone(req, "filters[city_rotation]")
        f = query_filter(req, "filters").merge("type" => [type],
                                               "city_rotation" => !rotation.nil? && BOOL_TRUE.include?(rotation))
        offers, stock = pool(state, f, p, cents)
        return failure(400, "No proxies available to order") if stock < n

        private_type = type == "private"
        ok(
          "geo_city" => offers.map(&:city).uniq, "geo_operator" => offers.map(&:operator).uniq,
          "rotate" => private_type ? { "configurable" => true, "freq" => nil } : SHARED_ROTATE,
          "network" => ["4g"], "vpn" => false, "fingerprint_supported" => private_type
        )
      end

      # Body of `sale/order` and `deferred-orders`: filters, period, price, showcase ids.
      def sale_body(req)
        body = body_of(req)
        errors = {}
        f = body_filter(body, errors)
        p = period(body["period"], errors)
        cents = price(body["price"], errors)
        has_proxy = !body["proxy_id"].nil?
        has_shop = !body["referrer_shop_id"].nil?
        if has_proxy && !has_shop
          errors["referrer_shop_id"] =
            ["The referrer shop id field is required when proxy id is present."]
        end
        errors["proxy_id"] = ["The proxy id field is required when referrer shop id is present."] if has_shop && !has_proxy
        # Showcases are not modelled: no proxy belongs to a seller.
        errors["proxy_id"] = ["The proxy_id is invalid."] if has_proxy && has_shop
        [f, p, cents, errors]
      end

      def sale_order(state, req)
        f, p, cents, errors = sale_body(req)
        return invalid(errors) unless errors.empty?

        offers, = pool(state, f, p, cents)
        return failure(400, "No proxies available to order") if offers.empty? || cents < MIN_PRICE
        return failure(400, "Insufficient funds.") if state.balance < cents

        ok({ "data" => order_view(state.buy(offers.first, p, cents, pick_protocol(offers.first, f))) }, 201)
      end

      def batch_order(state, req)
        body = body_of(req)
        errors = {}
        f = body_filter(body, errors)
        p = period(body["period"], errors)
        cents = price(body["price"], errors)
        n = count(body["count"], (2..10).to_a, errors)
        return invalid(errors) unless errors.empty?

        offers, stock = pool(state, f, p, cents)
        return failure(400, "No proxies available to order") if stock < n || cents < MIN_PRICE
        return failure(400, "Insufficient funds.") if state.balance < cents * n

        # The real job runs in the background; the mock buys all `count` at once (all or nothing).
        id = state.next_id
        state.batches[id] = state.now
        n.times do
          o = offers.find { |x| x.stock.positive? }
          state.buy(o, p, cents, pick_protocol(o, f), id)
        end
        at = State.iso(state.now)
        ok({ "data" => { "id" => id, "user_id" => State::USER_ID, "filters" => sale_filters(f), "period" => p,
                         "price" => State.from_cents(cents), "count" => n, "status" => "new",
                         "created_at" => at, "updated_at" => at } }, 201)
      end

      def subscription_view(s)
        { "id" => s[:id], "user_id" => State::USER_ID, "email" => s[:email], "filters" => s[:filters],
          "period" => s[:period], "check_at" => nil, "satisfied_at" => nil, "created_at" => State.iso(s[:at]),
          "updated_at" => State.iso(s[:at]) }
      end

      def subscribe(state, req) # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        body = body_of(req)
        errors = {}
        f = body_filter(body, errors)
        p = period(body["period"], errors, required: false)
        email = body["email"]
        if email.nil? || email == "" then errors["email"] = ["The email field is required."]
        elsif !email.is_a?(String) || !email.match?(/\A[^@\s]+@[^@\s]+\z/)
          errors["email"] = ["The email field must be a valid email address."]
        end
        return invalid(errors) unless errors.empty?

        stocked = in_stock(state, f).any? { |o| p.nil? ? !o.prices.empty? : !offer_price(o, p).nil? }
        return failure(400, "Proxy in stock") if stocked

        filters = sale_filters(f)
        same = state.subscriptions.find { |s| s[:email] == email && s[:period] == p && s[:filters] == filters }
        return ok("data" => subscription_view(same)) if same
        if state.subscriptions.size >= MAX_SUBSCRIPTIONS
          return failure(429,
                         "The limit of 25 active subscriptions has been reached")
        end

        sub = { id: state.next_id, email: email, filters: filters, period: p, at: state.now }
        state.subscriptions << sub
        ok({ "data" => subscription_view(sub) }, 201)
      end

      def deferred_view(d)
        # Nothing links it to a top-up in the mock, so it stays `new`.
        { "id" => d[:id], "user_id" => State::USER_ID, "payment_order_id" => nil, "shop_user_id" => nil,
          "proxy_id" => d[:proxy_id], "filters" => d[:filters], "period" => d[:period],
          "price" => State.from_cents(d[:price]), "test_allow_real" => false, "status" => "new", "order_id" => nil,
          "created_at" => State.iso(d[:at]), "updated_at" => State.iso(d[:at]) }
      end

      def deferred_orders(state, req)
        status = qone(req, "status")
        recent = qone(req, "recent")
        errors = {}
        errors["status"] = ["The selected status is invalid."] unless status.nil? || DEFERRED_STATUSES.include?(status)
        errors["recent"] = ["The recent field must be true or false."] unless [nil, "0", "1"].include?(recent)
        return invalid(errors) unless errors.empty?

        list = state.deferred.select { status.nil? || status == "new" }
                    .select { |d| recent != "1" || state.now - d[:at] <= 30 * 60 }
        ok("data" => list.map { |d| deferred_view(d) })
      end

      def create_deferred_order(state, req)
        f, p, cents, errors = sale_body(req)
        return invalid(errors) unless errors.empty?
        return failure(400, "No proxies available to order") if pool(state, f, p, cents).first.empty?

        d = { id: state.next_id, filters: sale_filters(f), period: p, price: cents, proxy_id: nil, at: state.now }
        state.deferred << d
        ok({ "data" => deferred_view(d) }, 201)
      end

      # ----- orders -----

      # `from`/`to` as seconds; a value without an offset is UTC+3, as on the backend.
      def parse_time(value)
        text = value.tr(" ", "T")
        text = "#{text}T00:00:00" unless text.include?("T")
        text = "#{text}+03:00" unless text.match?(/(?:[zZ]|[+-]\d{2}:?\d{2})\z/)
        Time.iso8601(text).to_i
      rescue ArgumentError
        nil
      end

      def list_orders(state, req) # rubocop:disable Metrics/AbcSize,Metrics/MethodLength,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        errors = {}
        bounds = {}
        %w[from to].each do |key|
          v = qone(req, key) or next
          bounds[key] = parse_time(v)
          errors[key] = ["The #{key} field must be a valid date."] if bounds[key].nil?
        end
        return invalid(errors) unless errors.empty?

        page = [1, qone(req, "page").to_i].max
        all = state.orders.values
                   .select { |o| o.start_at.between?(bounds["from"] || o.start_at, bounds["to"] || o.start_at) }
                   .sort_by { |o| -o.id }
        total = all.size
        last_page = [1, (total.to_f / PER_PAGE).ceil].max
        data = (all[(page - 1) * PER_PAGE, PER_PAGE] || []).map { |o| buyer_order_view(o) }
        path = "#{SITE}v1/orders/buyer"
        url = ->(n) { "#{path}?page=#{n}" }
        prev_page = page > 1 ? page - 1 : nil
        next_page = page < last_page ? page + 1 : nil
        pages = (1..last_page).map { |n| { "url" => url.call(n), "label" => n.to_s, "page" => n, "active" => n == page } }
        ok(
          "data" => data,
          "links" => { "first" => url.call(1), "last" => url.call(last_page), "prev" => prev_page && url.call(prev_page),
                       "next" => next_page && url.call(next_page) },
          "meta" => {
            "current_page" => page, "from" => data.empty? ? nil : ((page - 1) * PER_PAGE) + 1, "last_page" => last_page,
            "links" => [
              { "url" => prev_page && url.call(prev_page), "label" => "&laquo; Previous", "page" => prev_page,
                "active" => false },
              *pages,
              { "url" => next_page && url.call(next_page), "label" => "Next &raquo;", "page" => next_page, "active" => false }
            ],
            "path" => path, "per_page" => PER_PAGE, "to" => data.empty? ? nil : ((page - 1) * PER_PAGE) + data.size,
            "total" => total
          }
        )
      end

      def update_order(state, req, o)
        body = body_of(req)
        errors = {}
        update_freqs(o, body, errors)
        prolong = body["prolong_period"]
        if !prolong.nil? && int_in(prolong, o.periods).nil?
          errors["prolong_period"] = ["The selected renewal period is not available."]
        end
        return invalid(errors) unless errors.empty?
        return failure(400, "Proxy expired.") unless state.active?(o)

        apply_freqs(state, o, body)
        o.prolong_period = prolong&.to_i if body.key?("prolong_period")
        ok("data" => order_view(o))
      end

      def rotate_order(state, _req, o)
        return failure(400, "Order is not on sale") unless state.active?(o)

        wait = cooldown(state, o.rotated_by_order_at, 60)
        return wait if wait

        o.rotated_by_order_at = state.now
        ok({ "rotate_ip_available_in" => 60 }, 202)
      end

      def credentials(state, _req, o)
        return failure(400, "Order is not on sale") unless state.active?(o)

        ok("data" => { "protocol" => o.protocol, "host" => o.host, "port" => o.port, "login" => o.login,
                       "password" => o.password })
      end

      def external_ip(state, _req, o)
        state.active?(o) ? ok("ip" => "192.0.2.#{o.id % 256}") : failure(400, "Order is not on sale")
      end

      def vpn_config(state, _req, o)
        return failure(400, "Order is not on sale") unless state.active?(o)

        { status: 200, text: "client\ndev tun\nproto udp\nremote #{o.host} 1194\nauth-user-pass\n",
          headers: { "Content-Type" => "text/plain; charset=UTF-8",
                     "Content-Disposition" => 'attachment; filename="config.ovpn"' } }
      end

      def change_protocol(state, req, o)
        to = body_of(req)["protocol"]
        return invalid("protocol" => ["The protocol field is required."]) if to.nil?
        return invalid("protocol" => ["The selected protocol is invalid."]) if !%w[http socks5].include?(to) || to == o.protocol
        if !state.active?(o) || !o.protocols.include?(to) || o.protocol_changes >= 2
          return failure(400, "Protocol change is not available.")
        end

        changes = { "protocol" => { "from" => o.protocol, "to" => to }, "port" => { "from" => o.port, "to" => o.port + 10_000 } }
        o.protocol = to
        o.port += 10_000
        o.protocol_changes += 1
        o.updated_at = state.now
        id = state.next_id
        state.protocol_changes << { id: id, order_id: o.id, changes: changes, at: state.now }
        at = State.iso(state.now)
        ok({ "data" => { "id" => id, "order_id" => o.id, "changes" => changes, "created_at" => at, "updated_at" => at } }, 201)
      end

      def recovery_view(r)
        # The mock recovers at once: the reboot helps.
        { "id" => r[:id], "order_id" => r[:order_id], "replace_allowed" => r[:replace_allowed], "state" => "postcheck",
          "precheck" => false, "reboot" => "success", "postcheck" => true, "replace" => nil, "replace_changes" => nil,
          "status" => "success", "ticket_id" => nil, "available_in" => 0, "created_at" => State.iso(r[:at]),
          "updated_at" => State.iso(r[:at]) }
      end

      def recover(state, req, o)
        allowed = body_of(req)["replace_allowed"]
        return invalid("replace_allowed" => ["The replace allowed field is required."]) if allowed.nil?
        return invalid("replace_allowed" => ["The replace allowed field must be true or false."]) unless [true,
                                                                                                          false].include?(allowed)
        return failure(400, "Recovery is not supported.") unless o.type == "private"
        return failure(400, "Order is not on sale") unless state.active?(o)

        r = { id: state.next_id, order_id: o.id, replace_allowed: allowed, at: state.now }
        state.recoveries[r[:id]] = r
        ok({ "data" => recovery_view(r) }, 201)
      end

      def recovery(state, req)
        r = state.recoveries[req[:path][/\d+\z/].to_i]
        r ? ok("data" => recovery_view(r)) : not_found("ProxyRecovery")
      end

      def feedback(state, req, o) # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        body = body_of(req)
        errors = {}
        rating = nil
        if body.key?("rating")
          if [true, 1, "1"].include?(body["rating"]) then rating = true
          elsif [false, 0, "0"].include?(body["rating"]) then rating = false
          else errors["rating"] = ["The rating field must be true or false."]
          end
        end
        review = body["review"]
        if body.key?("review") && (!review.is_a?(String) || !(4..255).cover?(review.size))
          errors["review"] = ["The review field must be between 4 and 255 characters."]
        end
        return invalid(errors) unless errors.empty?

        existing = state.feedback[o.id]
        fb = existing || { id: state.next_id, rating: nil, review: nil, created_at: state.now }
        fb[:rating] = rating unless rating.nil?
        fb[:review] = review if body.key?("review")
        fb[:updated_at] = state.now
        state.feedback[o.id] = fb
        data = { "id" => fb[:id], "order_id" => o.id, "rating" => fb[:rating], "review" => fb[:review],
                 "created_at" => State.iso(fb[:created_at]), "updated_at" => State.iso(fb[:updated_at]) }
        ok({ "data" => data }, existing ? 200 : 201)
      end

      # ----- account -----

      def payment(state, _req)
        spent = state.orders.values.sum(&:price)
        ok("data" => {
             "payment" => {
               "id" => State::USER_ID, "id_user" => State::USER_ID, "spent" => spent / 100.0, "income_usd" => 0,
               "income_now" => 0, "created_at" => State.iso(state.now), "updated_at" => State.iso(state.now),
               "balance" => state.balance / 100.0
             },
             "bonus" => nil
           })
      end

      def check_balance(state, req)
        errors = {}
        cents = price(qone(req, "price"), errors)
        n = count(qone(req, "count"), (1..10).to_a, errors)
        return invalid(errors) unless errors.empty?

        total = cents * n
        enough = state.balance >= total
        usage = enough ? total : [state.balance, 0].max
        ok("data" => {
             "enough" => enough, "lack" => State.from_cents(enough ? 0 : total - [state.balance, 0].max),
             "bonus_usage" => "0.00", "bonus_left" => "0.00", "bonus_credit" => "0.00",
             "balance_usage" => State.from_cents(usage), "balance_left" => State.from_cents(state.balance - usage)
           })
      end

      def periods(_state, _req) = ok("data" => State::PERIODS.dup)

      def fee(_state, _req) = ok("data" => { "percent" => FEE_PERCENT, "min" => State.from_cents(MIN_PRICE) })

      # ----- routing -----

      Route = Struct.new(:verbs, :pattern, :handler, :order, :public, keyword_init: true)

      # `order: true`: the handler gets the order of the path id (unknown → 404) instead of the ids.
      def route(methods, pattern, handler, order: false, public: false)
        Route.new(verbs: methods, pattern: pattern, handler: handler, order: order, public: public)
      end

      ROUTES = [
        # Client API
        route(%w[GET], %r{\Aclient/v1/balance\z}, :balance),
        route(%w[GET], %r{\Aclient/v1/filters\z}, :filters),
        route(%w[GET], %r{\Aclient/v1/tariffs\z}, :tariffs),
        route(%w[POST], %r{\Aclient/v1/order\z}, :order),
        route(%w[GET], %r{\Aclient/v1/proxies\z}, :proxies),
        route(%w[GET], %r{\Aclient/v1/proxies/(\d+)\z}, :proxy, order: true),
        route(%w[PUT], %r{\Aclient/v1/proxies/(\d+)\z}, :update_proxy, order: true),
        route(%w[POST], %r{\Aclient/v1/proxies/(\d+)/rotate-city\z}, :rotate_city, order: true),
        route(%w[GET], %r{\Aclient/v1/proxies/(\d+)/fingerprint-profiles\z}, :fingerprint_profiles, order: true),
        route(%w[PUT], %r{\Aclient/v1/proxies/(\d+)/fingerprint\z}, :set_fingerprint, order: true),
        route(%w[GET POST PUT], %r{\Aclient/v1/rotate\z}, :rotate_by_token, public: true),
        # api/v1: sale
        route(%w[GET], %r{\Av1/sale/catalog\z}, :catalog, public: true),
        route(%w[GET], %r{\Av1/sale/countries\z}, :countries, public: true),
        route(%w[GET], %r{\Av1/sale/pools\z}, :pools),
        route(%w[GET], %r{\Av1/sale/offer\z}, :offer),
        route(%w[POST], %r{\Av1/sale/order\z}, :sale_order),
        route(%w[POST], %r{\Av1/sale/batchOrder\z}, :batch_order),
        route(%w[POST], %r{\Av1/sale/order/subscriptions\z}, :subscribe),
        route(%w[GET], %r{\Av1/deferred-orders\z}, :deferred_orders),
        route(%w[POST], %r{\Av1/deferred-orders\z}, :create_deferred_order),
        # api/v1: orders
        route(%w[GET], %r{\Av1/orders/buyer\z}, :list_orders),
        route(%w[PUT], %r{\Av1/orders/(\d+)\z}, :update_order, order: true),
        route(%w[POST], %r{\Av1/orders/(\d+)/rotate\z}, :rotate_order, order: true),
        route(%w[GET], %r{\Av1/orders/(\d+)/credentials\z}, :credentials, order: true),
        route(%w[GET], %r{\Av1/orders/(\d+)/external-ip\z}, :external_ip, order: true),
        route(%w[GET], %r{\Av1/orders/(\d+)/vpn-config\z}, :vpn_config, order: true),
        route(%w[POST], %r{\Av1/orders/(\d+)/protocol-change\z}, :change_protocol, order: true),
        route(%w[POST], %r{\Av1/orders/(\d+)/recover\z}, :recover, order: true),
        route(%w[GET], %r{\Av1/proxy-recoveries/(\d+)\z}, :recovery),
        route(%w[POST], %r{\Av1/orders/(\d+)/feedback\z}, :feedback, order: true),
        # api/v1: account
        route(%w[GET], %r{\Av1/user/payment\z}, :payment),
        route(%w[GET], %r{\Av1/user/payment/check-balance\z}, :check_balance),
        route(%w[GET], %r{\Av1/config/periods\z}, :periods),
        route(%w[GET], %r{\Av1/config/fee\z}, :fee)
      ].freeze

      # Runs the handler of `route`; `id` is the path id, if any.
      def dispatch(route, state, req, id)
        return public_send(route.handler, state, req) unless route.order

        o = state.orders[id] or return not_found
        public_send(route.handler, state, req, o)
      end

      DEFAULT_MESSAGES = {
        400 => "Bad Request", 401 => "Unauthenticated.", 403 => "This action is unauthorized.", 404 => "Order not found.",
        429 => "Too Many Attempts.", 456 => "Banned", 500 => "Server Error"
      }.freeze

      # Default body of a status queued by `fail_next` without a body.
      def default_body(status)
        return { "message" => "The given data was invalid.", "errors" => {} } if status == 422
        return {} if (200..299).cover?(status)

        { "message" => DEFAULT_MESSAGES.fetch(status, "Error") }
      end
    end
  end
end
