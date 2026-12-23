# frozen_string_literal: true

module Orrery
  # Permission slips inside a contract call. When someone other than the sender
  # must agree, the network asks for an entry signed by them.
  module Auth
    SIGNED = %i[soroban_credentials_address soroban_credentials_address_v2].freeze

    class << self
      # Who must sign this entry, or nil when the sender's own signature covers it.
      def signer(entry)
        credentials = address_credentials(entry)
        credentials && Address.from_xdr(credentials.address)
      end

      def signed?(entry)
        credentials = address_credentials(entry)
        credentials.nil? || credentials.signature.switch != :scv_void
      end

      # @param expires [Integer] the last ledger at which the permission counts
      def sign(entry, key, network:, expires:)
        kind = entry.credentials.switch
        unless SIGNED.include?(kind)
          raise Error, "Entries of type #{kind} have to be signed by the wallet that made them"
        end

        credentials = entry.credentials.value.with(signature_expiration_ledger: expires)
        owner = Address.from_xdr(credentials.address)
        raise InvalidInput, "This entry belongs to #{owner}, not #{key.address}" unless owner.base == key.address

        digest = Orrery.sha256(preimage(kind, credentials, entry.root_invocation, network).to_xdr)
        proof = Val.vec([Val.map([[Val.symbol(:public_key), Val.bytes(key.public_key)],
                                  [Val.symbol(:signature), Val.bytes(key.sign(digest))]])])
        entry.with(credentials: XDR::SorobanCredentials.new(kind, credentials.with(signature: proof)))
      end

      private

      def address_credentials(entry)
        case entry.credentials.switch
        when :soroban_credentials_source_account then nil
        when :soroban_credentials_address_with_delegates then entry.credentials.value.address_credentials
        else entry.credentials.value
        end
      end

      # The newer kind also signs the address, so a signature cannot be reused for
      # another account that has the same key.
      def preimage(kind, credentials, invocation, network)
        fields = { network_id: network.id, nonce: credentials.nonce, invocation: invocation,
                   signature_expiration_ledger: credentials.signature_expiration_ledger }
        if kind == :soroban_credentials_address_v2
          XDR::HashIDPreimage.new(:envelope_type_soroban_authorization_with_address,
                                  XDR::HashIDPreimageSorobanAuthorizationWithAddress.new(address: credentials.address, **fields))
        else
          XDR::HashIDPreimage.new(:envelope_type_soroban_authorization,
                                  XDR::HashIDPreimageSorobanAuthorization.new(**fields))
        end
      end
    end
  end
end
