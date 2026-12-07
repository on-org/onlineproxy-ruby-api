# frozen_string_literal: true

require "uri"

module OnlineProxy
  # Client-side normalisation of server quirks and request encoding shared by the sections.
  module Normalize
    module_function

    # Filter keys (`geo_country`, ...) of the API; each takes a list of Strings.
    FILTER_KEYS = %i[geo_country geo_region geo_city geo_operator type protocol].freeze

    # A list that may arrive as an object with numeric keys ({"0" => "RU", "2" => "BG"}): its values, in order.
    def list(value)
      case value
      when Array then value.dup
      when Hash then value.values
      else []
      end
    end

    # Filter Hash (symbol or string keys: geo_country, geo_region, geo_city, geo_operator, type, protocol, and
    # city_rotation when `rotation`) → wire keys, in that order. Empty lists are dropped; an unknown key raises
    # ArgumentError (a typo would otherwise widen a purchase silently).
    def filter(value, rotation: true)
      return {} if value.nil?
      raise ArgumentError, "filters must be a Hash, got #{value.class}" unless value.is_a?(Hash)

      given = value.transform_keys(&:to_sym)
      allowed = rotation ? [*FILTER_KEYS, :city_rotation] : FILTER_KEYS
      unknown = given.keys - allowed
      raise ArgumentError, "unknown filter #{unknown.first.inspect} (#{allowed.join(", ")})" unless unknown.empty?

      out = {}
      FILTER_KEYS.each do |key|
        values = Array(given[key]).map(&:to_s)
        out[key] = values unless values.empty?
      end
      out[:city_rotation] = given[:city_rotation] unless given[:city_rotation].nil?
      out
    end

    # URL query: booleans 1/0, Arrays `key[]=`, Hashes `key[sub]=`; nil, "" and [] are omitted.
    def query(params)
      pairs = []
      params.each { |key, value| query_pair(key.to_s, value, pairs) }
      URI.encode_www_form(pairs)
    end

    def query_pair(key, value, out)
      case value
      when nil, "" then nil
      when true then out << [key, "1"]
      when false then out << [key, "0"]
      when Array then value.each { |item| out << ["#{key}[]", item.to_s] }
      when Hash then value.each { |sub, item| query_pair("#{key}[#{sub}]", item, out) }
      else out << [key, value.to_s]
      end
    end

    # A path id: a positive Integer, else ArgumentError (never sent to the server).
    def path_id(value)
      raise ArgumentError, "expected a positive Integer id, got #{value.inspect}" unless value.is_a?(Integer) && value.positive?

      value
    end
  end
end
