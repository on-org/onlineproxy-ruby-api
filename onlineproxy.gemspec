# frozen_string_literal: true

require_relative "lib/onlineproxy/version"

Gem::Specification.new do |spec|
  spec.name = "onlineproxy"
  spec.version = OnlineProxy::VERSION
  spec.authors = ["s00d"]
  spec.email = ["support@onlinesim.ru"]

  spec.summary = "Ruby client for the OnlineProxy API: buy mobile proxies, manage and rotate them."
  spec.description = "Zero-dependency Ruby client for the OnlineProxy API (Net::HTTP + JSON from the standard library), " \
                     "with a built-in offline mock for tests."
  spec.homepage = "https://github.com/on-org/onlineproxy-ruby-api"
  spec.license = "Apache-2.0"
  spec.required_ruby_version = ">= 3.0"

  spec.metadata = {
    # The tag's tree, not the bare repo URL: RubyGems warns when source_code_uri repeats homepage.
    "source_code_uri" => "#{spec.homepage}/tree/#{spec.version}",
    "documentation_uri" => "https://on-org.github.io/onlineproxy-ruby-api/",
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb", "README.md", "CHANGELOG.md", "LICENSE"]
  spec.require_paths = ["lib"]
end
