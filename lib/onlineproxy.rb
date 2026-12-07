# frozen_string_literal: true

require_relative "onlineproxy/version"
require_relative "onlineproxy/errors"
require_relative "onlineproxy/normalize"
require_relative "onlineproxy/transport"
require_relative "onlineproxy/client_api"
require_relative "onlineproxy/sale"
require_relative "onlineproxy/orders"
require_relative "onlineproxy/account"
require_relative "onlineproxy/client"

# Ruby client for the OnlineProxy API. Entry point: OnlineProxy::Client.
module OnlineProxy
  # Offline fake of the API for tests (lib/onlineproxy/mock.rb). Loaded on first use, so it costs nothing otherwise.
  autoload :MockOnlineProxy, File.expand_path("onlineproxy/mock", __dir__)
end
