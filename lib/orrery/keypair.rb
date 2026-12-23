# frozen_string_literal: true

module Orrery
  # An account's keys. With only the public half it can check signatures; with the
  # secret half it can also sign.
  class KeyPair
    # Fixed bytes that wrap a raw Ed25519 key so OpenSSL can read it.
    PRIVATE_PREFIX = ["302e020100300506032b657004220420"].pack("H*").freeze
    PUBLIC_PREFIX = ["302a300506032b6570032100"].pack("H*").freeze

    attr_reader :public_key

    class << self
      # A brand new account key from the system's secure random source.
      def random
        require "securerandom"
        from_seed(SecureRandom.random_bytes(32))
      end

      # @param secret [String] a secret key starting with S
      def from_secret(secret)
        kind, seed = StrKey.decode(secret)
        raise InvalidInput, "A secret key starts with S" unless kind == :secret

        from_seed(seed)
      end

      # @param address [String] an account address starting with G
      def from_address(address)
        parsed = Address.parse(address)
        raise InvalidInput, "#{address} is not a G address" unless parsed.account?

        new(parsed.payload)
      end

      def from_seed(seed)
        require "openssl"
        raise InvalidInput, "A seed is exactly 32 bytes" unless seed.bytesize == 32

        key = OpenSSL::PKey.read(PRIVATE_PREFIX + seed.b)
        new(key.public_to_der.byteslice(-32, 32), key, seed)
      end
    end

    def initialize(public_key, private_key = nil, seed = nil)
      @public_key = public_key.b.freeze
      @private_key = private_key
      @seed = seed
    end

    def address = StrKey.encode(:account, public_key)
    alias to_s address

    def can_sign? = !@private_key.nil?

    # The secret key as text. Anyone who has it controls the account.
    def secret
      raise Error, "This key pair only has a public key" unless @seed

      StrKey.encode(:secret, @seed)
    end

    def sign(message)
      raise Error, "This key pair only has a public key, so it cannot sign" unless can_sign?

      @private_key.sign(nil, message)
    end

    def verify(signature, message)
      require "openssl"
      return false unless signature.bytesize == 64

      @verifier ||= OpenSSL::PKey.read(PUBLIC_PREFIX + public_key)
      @verifier.verify(nil, signature, message)
    rescue OpenSSL::PKey::PKeyError
      false
    end

    # The last four bytes of the public key, which tell the network which key a
    # signature belongs to.
    def hint = public_key.byteslice(-4, 4)

    def sign_decorated(message)
      XDR::DecoratedSignature.new(hint: hint, signature: sign(message))
    end

    # The secret is never printed.
    def inspect = "#<Orrery::KeyPair #{address}#{" can sign" if can_sign?}>"
  end
end
