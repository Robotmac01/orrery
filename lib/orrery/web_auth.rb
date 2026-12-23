# frozen_string_literal: true

require "json"
require "uri"
require "securerandom"
require_relative "http"
require_relative "stellar_toml"

module Orrery
  # Signing in with a Stellar account, by the SEP-10 standard. The server sends a
  # transaction that can never run, and the account's owner signs it.
  #
  # As a visitor:
  #   token = Orrery::WebAuth.at("example.com").sign_in(key)
  #
  # As the website: see Orrery::WebAuth::Server.
  module WebAuth
    # The challenge or its signatures are not acceptable.
    class Rejected < Error; end

    NONCE = %r{\A[A-Za-z0-9+/]{64}\z}
    # Clocks differ a little, so a challenge from the near future is accepted.
    CLOCK_SKEW = 60

    # Finds a service's sign in address from its stellar.toml.
    # @return [Visitor]
    def self.at(domain, network: Network::MAINNET, http: HTTP.new)
      toml = StellarToml.fetch(domain, http: http)
      raise NotFound, "#{toml.domain} does not offer sign in with Stellar" unless toml.web_auth_endpoint && toml.signing_key

      Visitor.new(endpoint: toml.web_auth_endpoint, signing_key: toml.signing_key, home_domain: toml.domain,
                  network: network, http: http)
    end

    # A challenge transaction whose every rule has been checked.
    class Challenge
      attr_reader :transaction, :account, :home_domain, :client_domain, :client_domain_account

      # @param account [String, nil] the account it must be for, when that is known
      # @raise [Rejected] with the rule that was broken
      def self.read(text, server_account:, home_domain:, web_auth_domain:, network: Network::MAINNET, account: nil, now: Time.now.to_i)
        new(text, network).tap { |challenge| challenge.check(server_account, Array(home_domain), web_auth_domain, account, now) }
      end

      def initialize(text, network)
        @transaction = begin
          Transaction.from_base64(text, network: network)
        rescue Error, ArgumentError => e
          raise Rejected, "The challenge cannot be read: #{e.message}"
        end
        raise Rejected, "A challenge cannot be a fee bump" unless @transaction.is_a?(Transaction)
      end

      # The number that tells apart people who share one account, or nil.
      def memo = transaction.tx.memo.switch == :memo_id ? transaction.tx.memo.value : nil

      # What identifies this person: M..., G...:memo or G...
      def subject = memo ? "#{account}:#{memo}" : account.to_s

      def expires_at = transaction.tx.cond.value.max_time

      def check(server_account, home_domains, web_auth_domain, expected, now)
        server = Address.parse(server_account)
        check_outside(server, now)
        first, *rest = transaction.operations
        check_first(first, home_domains, expected)
        rest.each { |operation| check_extra(operation, server, web_auth_domain) }
        raise Rejected, "The server did not sign this challenge" unless transaction.signed_by?(server.to_s)
      end

      private

      def check_outside(server, now)
        tx = transaction.tx
        raise Rejected, "The challenge is not from #{server}" unless transaction.source == server
        raise Rejected, "The challenge has a sequence number, so it could really run" unless transaction.sequence.zero?
        raise Rejected, "The challenge has no time limit" unless tx.cond.switch == :precond_time && tx.cond.value.max_time.positive?
        raise Rejected, "The challenge has expired" if now > tx.cond.value.max_time
        raise Rejected, "The challenge is not valid yet" if now < tx.cond.value.min_time - CLOCK_SKEW
        raise Rejected, "The challenge may only carry a number as its memo" unless %i[memo_none memo_id].include?(tx.memo.switch)
      end

      def check_first(operation, home_domains, expected)
        data = data_of(operation)
        @account = Address.from_xdr(operation.source_account)
        @home_domain = home_domains.find { |domain| data.data_name == "#{domain} auth" }
        raise Rejected, "The challenge is for #{data.data_name.inspect}, not #{home_domains.join(" or ")}" unless home_domain
        raise Rejected, "The challenge has no random value of 48 bytes" unless data.data_value.to_s.match?(NONCE)
        raise Rejected, "An M address cannot also have a memo" if memo && account.id
        raise Rejected, "The challenge is for another account" if expected && account != Address.parse(expected)
      end

      def check_extra(operation, server, web_auth_domain)
        data = data_of(operation)
        source = Address.from_xdr(operation.source_account)
        if data.data_name == "client_domain"
          raise Rejected, "The challenge names two client domains" if client_domain

          @client_domain = data.data_value.to_s
          @client_domain_account = source
          return
        end
        raise Rejected, "The challenge has an extra operation that is not from the server" unless source == server
        return unless data.data_name == "web_auth_domain" && data.data_value != web_auth_domain

        raise Rejected, "The challenge is for #{data.data_value.inspect}, not #{web_auth_domain}"
      end

      # Only notes are allowed. Anything else could move money if the rules changed.
      def data_of(operation)
        unless operation && operation.body.switch == :manage_data && operation.source_account
          raise Rejected, "The challenge may only hold data operations that name their account"
        end

        operation.body.value
      end
    end

    # Signs in to a service that uses SEP-10.
    class Visitor
      attr_reader :endpoint, :signing_key, :home_domain, :network

      def initialize(endpoint:, signing_key:, home_domain:, network: Network::MAINNET, http: HTTP.new)
        @endpoint = URI(endpoint)
        raise InvalidInput, "The sign in address must start with https" unless @endpoint.is_a?(URI::HTTPS)

        @signing_key = Address.parse(signing_key).to_s
        @home_domain = home_domain
        @network = network
        @http = http
      rescue URI::InvalidURIError
        raise InvalidInput, "The sign in address is not written correctly"
      end

      # Does everything: asks for a challenge, checks it, signs it and trades it in.
      #
      # @param account [String, nil] when it is not the key's own account
      # @param memo [Integer, nil] who this is, when several people share the account
      # @param client_domain [String, nil] your wallet's own domain, if the service asks for it
      # @param client_key [KeyPair, nil] the SIGNING_KEY of that domain
      # @return [String] a token to send as "Authorization: Bearer ..."
      def sign_in(*keys, account: keys.first&.address, memo: nil, client_domain: nil, client_key: nil)
        raise InvalidInput, "Pass a key to sign with" if keys.empty?

        signed = challenge(account, memo: memo, client_domain: client_domain).transaction.sign(*keys)
        signed.sign(client_key) if client_key
        exchange(signed)
      end

      # Fetches a challenge and checks every rule, so it is safe to sign.
      # @return [Challenge]
      def challenge(account, memo: nil, client_domain: nil)
        query = { account: Address.parse(account).to_s, memo: memo, home_domain: home_domain, client_domain: client_domain }.compact
        address = endpoint.dup
        address.query = [endpoint.query, URI.encode_www_form(query)].compact.join("&")
        answer = ask(:get, address)
        passphrase = answer["network_passphrase"]
        raise Rejected, "#{home_domain} signs people in on another network" if passphrase && passphrase != network.passphrase

        found = Challenge.read(answer["transaction"].to_s, server_account: signing_key, home_domain: home_domain,
                                                           web_auth_domain: web_auth_domain, network: network, account: account)
        raise Rejected, "The challenge has a different memo" unless found.memo == memo
        raise Rejected, "The challenge has a different client domain" unless [nil, client_domain].include?(found.client_domain)

        found
      end

      # Trades a signed challenge for a token.
      def exchange(transaction)
        answer = ask(:post, endpoint, body: JSON.generate(transaction: transaction.to_base64), headers: { "Content-Type" => "application/json" })
        token = answer["token"]
        token.is_a?(String) && !token.empty? ? token : raise(Rejected, "#{home_domain} did not return a token")
      end

      def web_auth_domain = endpoint.port == 443 ? endpoint.host : "#{endpoint.host}:#{endpoint.port}"

      private

      def ask(verb, address, **options)
        answer = @http.request(verb, address.to_s, limit: 100 * 1024, **options)
        return answer.json if answer.ok?

        reason = begin
          answer.json["error"]
        rescue NetworkError
          nil
        end
        raise Rejected, "#{home_domain} refused: #{reason || "HTTP #{answer.status}"}"
      end
    end

    # Remembers used challenges in this process, so each gives one token at most.
    # With several processes, pass something shared with the same method. It must
    # return true only the first time an ID is seen.
    class UsedOnce
      def initialize
        @seen = {}
        @lock = Mutex.new
      end

      def first?(id, expires_at)
        @lock.synchronize do
          now = Time.now.to_i
          @seen.delete_if { |_, expiry| expiry < now - CLOCK_SKEW }
          next false if @seen.key?(id)

          @seen[id] = expires_at
          true
        end
      end
    end

    # Lets people sign in to your website with their Stellar account.
    #
    #   auth = Orrery::WebAuth::Server.new(key: key, home_domain: "example.com", token_secret: ENV.fetch("TOKEN_SECRET"))
    #   auth.challenge(params[:account])      # answer GET with this, as JSON
    #   auth.token(params[:transaction])      # answer POST with { token: ... }
    #   auth.verify(token)                    # on later requests: who is this?
    class Server
      CHALLENGE_LIFETIME = 900
      Identity = ::Struct.new(:account, :memo, :client_domain, :subject, :expires_at)

      # @param key [KeyPair] the SIGNING_KEY in your stellar.toml. Keep no money in it.
      # @param token_secret [String] at least 32 random bytes, known only to your servers
      # @param threshold [Symbol] :low, :medium or :high. How much of a shared account must sign.
      # @param client_domains [Array<String>, nil] wallets that may prove which wallet they are
      def initialize(key:, home_domain:, token_secret:, web_auth_domain: home_domain, client: nil, network: Network::MAINNET,
                     token_lifetime: 86_400, threshold: :medium, client_domains: [], used: UsedOnce.new, http: HTTP.new)
        raise InvalidInput, "The server's key must be able to sign" unless key.can_sign?
        raise InvalidInput, "token_secret must be at least 32 bytes" if token_secret.bytesize < 32
        raise InvalidInput, "threshold is :low, :medium or :high" unless %i[low medium high].include?(threshold)
        raise InvalidInput, "The home domain is at most 59 bytes" if home_domain.bytesize > 59

        @key = key
        @home_domain = home_domain
        @web_auth_domain = web_auth_domain
        @token_secret = token_secret
        @network = network
        @client = client || Client.new(network: network)
        @token_lifetime = token_lifetime
        @threshold = threshold
        @client_domains = client_domains
        @used = used
        @http = http
      end

      # @return [Hash] to send as JSON
      def challenge(account, memo: nil, client_domain: nil)
        account = Address.parse(account)
        raise InvalidInput, "Sign in needs a G or M address" unless account.base.account?
        raise InvalidInput, "An M address cannot also have a memo" if memo && account.id

        now = Time.now.to_i
        builder = TransactionBuilder.new(source: @key, sequence: -1, network: @network, memo: memo && whole(memo),
                                         valid_after: now, valid_until: now + CHALLENGE_LIFETIME)
        builder.manage_data(name: "#{@home_domain} auth", value: [SecureRandom.random_bytes(48)].pack("m0"), source: account)
        builder.manage_data(name: "web_auth_domain", value: @web_auth_domain, source: @key)
        builder.manage_data(name: "client_domain", value: client_domain, source: client_account(client_domain)) if client_domain
        { "transaction" => builder.build.sign(@key).to_base64, "network_passphrase" => @network.passphrase }
      end

      # Checks a signed challenge and who signed it. Each one works once.
      # @return [String] a token for later requests
      # @raise [Rejected]
      def token(transaction)
        challenge = Challenge.read(transaction, server_account: @key, home_domain: @home_domain,
                                                web_auth_domain: @web_auth_domain, network: @network)
        check_signatures(challenge)
        raise Rejected, "This challenge was already used" unless @used.first?(challenge.transaction.id, challenge.expires_at)

        require "jwt"
        now = Time.now.to_i
        claims = { iss: issuer, sub: challenge.subject, iat: now, exp: now + @token_lifetime, jti: challenge.transaction.id,
                   home_domain: @home_domain, client_domain: challenge.client_domain }.compact
        JWT.encode(claims, @token_secret, "HS256")
      end

      # @return [Identity]
      # @raise [Rejected] when it is expired, altered or from somewhere else
      def verify(token)
        require "jwt"
        claims, = JWT.decode(token.to_s, @token_secret, true, algorithm: "HS256", iss: issuer, verify_iss: true,
                                                              verify_iat: true, required_claims: %w[iss sub iat exp])
        account, memo = claims["sub"].split(":", 2)
        Identity.new(account, memo && Integer(memo, 10), claims["client_domain"], claims["sub"], claims["exp"])
      rescue JWT::DecodeError => e
        raise Rejected, "The token is not valid: #{e.message}"
      end

      private

      def issuer = "https://#{@web_auth_domain}"

      def whole(memo)
        Integer(memo.to_s, 10)
      rescue ArgumentError
        raise InvalidInput, "The memo must be a whole number"
      end

      def client_account(domain)
        raise InvalidInput, "#{domain} is not a wallet this website accepts" unless @client_domains.include?(domain)

        StellarToml.fetch(domain, http: @http).signing_key || raise(NotFound, "#{domain} does not publish a SIGNING_KEY")
      end

      # Every signature must belong to someone who has a say in the account. One
      # that does not is refused, not ignored.
      def check_signatures(challenge)
        left = take(challenge, challenge.transaction.signatures, @key.address, "the server")
        if challenge.client_domain
          unless @client_domains.include?(challenge.client_domain)
            raise Rejected, "#{challenge.client_domain} is not a wallet this website accepts"
          end

          left = take(challenge, left, challenge.client_domain_account.base.to_s, challenge.client_domain)
        end
        raise Rejected, "The account did not sign" if left.empty?

        weights, needed = authority(challenge.account.base.to_s)
        total = 0
        weights.each do |address, weight|
          rest = without(challenge, left, address)
          next if rest.length == left.length

          total += weight
          left = rest
        end
        raise Rejected, "Someone signed who has no say in this account" unless left.empty?
        raise Rejected, "More of the account's signers must sign" if total < needed
      end

      # An account that does not exist yet has only its own key.
      def authority(address)
        account = @client.account(address)
        signers = account.signers.select { |key, weight| key.start_with?("G") && weight.positive? }
        signers[address] = account.thresholds[:master] if account.thresholds[:master].positive?
        signers.delete(@key.address)
        [signers, [account.thresholds[@threshold], 1].max]
      rescue NotFound
        [{ address => 1 }, 1]
      end

      def take(challenge, signatures, address, name)
        rest = without(challenge, signatures, address)
        raise Rejected, "#{name} did not sign" if rest.length == signatures.length

        rest
      end

      # Removes one signature that this address made, if there is one.
      def without(challenge, signatures, address)
        key = KeyPair.from_address(address)
        mine = signatures.index { |item| item.hint == key.hint && key.verify(item.signature, challenge.transaction.hash_bytes) }
        mine ? signatures.each_with_index.reject { |_, index| index == mine }.map(&:first) : signatures
      end
    end
  end
end
