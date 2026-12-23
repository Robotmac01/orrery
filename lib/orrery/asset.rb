# frozen_string_literal: true

module Orrery
  # XLM, or an asset named by its code and the account that issues it.
  class Asset
    attr_reader :code, :issuer

    class << self
      def native = @native ||= new("XLM", nil)

      # Accepts "native", "XLM", "CODE:ISSUER" or an Asset.
      def parse(value)
        return value if value.is_a?(Asset)

        code, issuer, extra = value.to_s.split(":", 3)
        return native if issuer.nil? && %w[native XLM].include?(code)
        raise InvalidInput, "Write an asset as CODE:ISSUER, got #{value.inspect}" if issuer.nil? || extra

        new(code, issuer)
      end

      def from_xdr(value)
        case value.switch
        when :asset_type_native then native
        when :asset_type_credit_alphanum4, :asset_type_credit_alphanum12
          new(value.value.asset_code.delete("\0"), Address.from_xdr(value.value.issuer).to_s)
        else raise InvalidInput, "Pool shares are not an asset"
        end
      end
    end

    def initialize(code, issuer)
      unless issuer.nil?
        raise InvalidInput, "#{code.inspect} is not an asset code" unless code.match?(/\A[A-Za-z0-9]{1,12}\z/)

        issuer = KeyPair.from_address(issuer).address
      end
      @code = code
      @issuer = issuer
    end

    def native? = issuer.nil?
    def to_s = native? ? "native" : "#{code}:#{issuer}"
    def ==(other) = other.is_a?(Asset) && to_s == other.to_s
    alias eql? ==
    def hash = to_s.hash
    def inspect = "#<Orrery::Asset #{self}>"

    # Assets, trustlines and trust changes share one layout under three names.
    def to_xdr_object(type = XDR::Asset)
      return type.new(:asset_type_native) if native?

      account = Address.parse(issuer).to_account_id
      if code.length <= 4
        type.new(:asset_type_credit_alphanum4, XDR::AlphaNum4.new(asset_code: code.b.ljust(4, "\0"), issuer: account))
      else
        type.new(:asset_type_credit_alphanum12, XDR::AlphaNum12.new(asset_code: code.b.ljust(12, "\0"), issuer: account))
      end
    end

    # The address of the built in contract for this asset. It is worked out, not
    # looked up, and is the same whether or not anyone has switched it on.
    def contract_address(network = Network::MAINNET)
      preimage = XDR::ContractIDPreimage.new(:contract_id_preimage_from_asset, to_xdr_object)
      Contract.address_for(preimage, network)
    end
  end
end
