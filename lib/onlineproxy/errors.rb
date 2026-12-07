# frozen_string_literal: true

module OnlineProxy
  # Base class of every error raised by the SDK.
  class Error < StandardError; end

  # The API answered with an error: a non-2xx status with a JSON body, or a 2xx body that is only
  # `{"error": "..."}` (billing errors of `sale/order`, `sale/batchOrder`, `user/payment/check-balance`).
  # Branch on the class or `status`, never on `message` (it is localized).
  class ApiError < Error
    # HTTP status (200 for the billing quirk).
    attr_reader :status
    # Field path (dot notation, e.g. "filters.type") => messages; `{}` unless the server sent `errors`.
    attr_reader :errors
    # The parsed response body.
    attr_reader :body

    def initialize(status, message, errors: {}, body: nil)
      super(message)
      @status = status
      @errors = errors
      @body = body
    end
  end

  # 401 or 403: missing or wrong token, API access disabled, IP not allowed, or someone else's resource.
  class AuthError < ApiError; end

  # 456: the account is banned.
  class BannedError < ApiError; end

  # 404: the id in the path does not exist.
  class NotFoundError < ApiError; end

  # 422: validation failed; see `errors`.
  class ValidationError < ApiError; end

  # 429: rate limit or a per-proxy cooldown.
  class RateLimitError < ApiError
    # Seconds from the `Retry-After` header; nil when the server sent none (e.g. the subscription limit).
    attr_reader :retry_after

    def initialize(status, message, errors: {}, body: nil, retry_after: nil)
      super(status, message, errors: errors, body: body)
      @retry_after = retry_after
    end
  end

  # Network failure, request timeout, or a response that is not JSON where JSON was expected.
  class TransportError < Error
    # HTTP status, or nil when no response arrived (network error, timeout).
    attr_reader :status
    # Start of the response body (up to 500 chars), empty when none.
    attr_reader :body

    def initialize(message, status: nil, body: "")
      super(message)
      @status = status
      @body = body
    end
  end
end
