# frozen_string_literal: true

require "json"
require_relative "http"

module Orrery
  # The file a service publishes about itself on Stellar (SEP-1).
  #
  #   toml = Orrery::StellarToml.fetch("circle.com")
  #   toml["CURRENCIES"]
  class StellarToml
    LIMIT = 100 * 1024
    # A public host name. Numbers, "localhost" and paths are refused, so a name
    # that came from a stranger cannot point at a machine inside your network.
    DOMAIN = /\A(?=.{4,253}\z)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]\z/i

    attr_reader :domain, :fields

    class << self
      def fetch(domain, http: HTTP.new)
        domain = check(domain)
        answer = http.request(:get, "https://#{domain}/.well-known/stellar.toml", headers: { "Accept" => "text/plain" }, limit: LIMIT)
        raise NotFound, "#{domain} does not publish a stellar.toml (HTTP #{answer.status})" unless answer.ok?

        new(domain, answer.body)
      end

      def check(domain)
        raise InvalidInput, "#{domain.inspect} is not a domain name" unless domain.to_s.match?(DOMAIN)

        domain.to_s.downcase
      end
    end

    def initialize(domain, text)
      require "tomlrb"
      @domain = domain
      @fields = Tomlrb.parse(text)
    rescue Tomlrb::ParseError, ArgumentError
      raise InvalidInput, "The stellar.toml of #{domain} is not written correctly"
    end

    def [](name) = fields[name.to_s]
    def signing_key = self["SIGNING_KEY"]
    def web_auth_endpoint = self["WEB_AUTH_ENDPOINT"]
    def horizon_url = self["HORIZON_URL"]
    def inspect = "#<Orrery::StellarToml #{domain}>"
  end
end
