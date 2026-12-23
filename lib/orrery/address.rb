# frozen_string_literal: true

module Orrery
  # Anything that can hold or receive value: an account (G), an account with an
  # ID attached (M), a contract (C), a claimable balance (B) or a pool (L).
  class Address
    attr_reader :kind, :payload

    KINDS = %i[account muxed_account contract claimable_balance liquidity_pool].freeze

    class << self
      # Accepts text, an Address or a KeyPair.
      def parse(value)
        case value
        when Address then value
        when KeyPair then new(:account, value.public_key)
        else
          kind, payload = StrKey.decode(value)
          raise InvalidInput, "That is a secret key. Use its public address here." if kind == :secret
          raise InvalidInput, "#{value} is not an address" unless KINDS.include?(kind)

          new(kind, payload)
        end
      end

      # An account address carrying an ID, so one account can tell customers apart.
      def muxed(account, id)
        base = parse(account)
        raise InvalidInput, "Only a G address can carry an ID" unless base.kind == :account
        raise InvalidInput, "The ID must be between 0 and 2**64 - 1" unless XDR::UHYPER.range.cover?(id)

        new(:muxed_account, base.payload + [id].pack("Q>"))
      end

      def from_xdr(value)
        case value
        when XDR::PublicKey then new(:account, value.ed25519)
        when XDR::MuxedAccount
          return new(:account, value.ed25519) if value.switch == :key_type_ed25519

          new(:muxed_account, value.med25519.ed25519 + [value.med25519.id].pack("Q>"))
        when XDR::SCAddress then from_sc_address(value)
        else raise InvalidInput, "Cannot read an address from #{value.class}"
        end
      end

      private

      def from_sc_address(value)
        case value.switch
        when :sc_address_type_account then new(:account, value.account_id.ed25519)
        when :sc_address_type_contract then new(:contract, value.contract_id)
        when :sc_address_type_muxed_account
          new(:muxed_account, value.muxed_account.ed25519 + [value.muxed_account.id].pack("Q>"))
        when :sc_address_type_claimable_balance
          new(:claimable_balance, "\0".b + value.claimable_balance_id.v0)
        when :sc_address_type_liquidity_pool then new(:liquidity_pool, value.liquidity_pool_id)
        else raise InvalidInput, "Addresses of type #{value.switch} have no text form yet"
        end
      end
    end

    def initialize(kind, payload)
      @kind = kind
      @payload = payload.b.freeze
    end

    def account? = kind == :account
    def contract? = kind == :contract

    # The ID in an M address, or nil.
    def id
      payload.byteslice(32, 8).unpack1("Q>") if kind == :muxed_account
    end

    # The G address behind an M address.
    def base
      kind == :muxed_account ? Address.new(:account, payload.byteslice(0, 32)) : self
    end

    def to_s = StrKey.encode(kind, payload)
    alias to_str to_s

    def inspect = "#<Orrery::Address #{self}>"

    def ==(other)
      other.is_a?(Address) ? kind == other.kind && payload == other.payload : to_s == other
    end

    def eql?(other) = other.is_a?(Address) && self == other
    def hash = [kind, payload].hash

    # For operations that take an account and refuse an ID.
    def to_account_id
      raise InvalidInput, "#{self} is not a G address" unless kind == :account

      XDR::PublicKey.new(:public_key_type_ed25519, payload)
    end

    # For operations that take an account with or without an ID.
    def to_muxed_account
      case kind
      when :account then XDR::MuxedAccount.new(:key_type_ed25519, payload)
      when :muxed_account
        XDR::MuxedAccount.new(:key_type_muxed_ed25519,
                              XDR::MuxedAccountMed25519.new(id: id, ed25519: payload.byteslice(0, 32)))
      else raise InvalidInput, "#{self} is not an account. To pay a contract, call the asset's transfer function."
      end
    end

    def to_sc_address
      case kind
      when :account then XDR::SCAddress.new(:sc_address_type_account, to_account_id)
      when :contract then XDR::SCAddress.new(:sc_address_type_contract, payload)
      when :muxed_account
        XDR::SCAddress.new(:sc_address_type_muxed_account,
                           XDR::MuxedEd25519Account.new(id: id, ed25519: payload.byteslice(0, 32)))
      when :claimable_balance
        XDR::SCAddress.new(:sc_address_type_claimable_balance,
                           XDR::ClaimableBalanceID.new(:claimable_balance_id_type_v0, payload.byteslice(1, 32)))
      when :liquidity_pool then XDR::SCAddress.new(:sc_address_type_liquidity_pool, payload)
      end
    end
  end
end
