# frozen_string_literal: true

module Orrery
  # Collects operations and settings, then produces a Transaction.
  # Client#transaction creates one with the right sequence number.
  class TransactionBuilder
    include Operations

    MINIMUM_FEE = 100
    # Long enough to sign and send, short enough that a lost transaction cannot
    # surprise anyone later.
    DEFAULT_LIFETIME = 300

    attr_reader :operations

    # @param sequence [Integer] the account's current sequence number
    # @param fee [Integer] the most to pay per operation, in stroops
    # @param memo [String, Integer, XDR::Memo, nil] text up to 28 bytes, or a number
    # @param valid_for [Integer, nil] seconds until it expires, or nil for never
    def initialize(source:, sequence:, network: Network::MAINNET, fee: MINIMUM_FEE, memo: nil,
                   valid_for: DEFAULT_LIFETIME, valid_after: nil, valid_until: nil,
                   ledger_bounds: nil, extra_signers: [], soroban_data: nil)
      raise InvalidInput, "The fee must be at least #{MINIMUM_FEE} stroops per operation" if fee < MINIMUM_FEE

      @source = Address.parse(source)
      @sequence = sequence
      @network = network
      @fee = fee
      @memo = memo
      @valid_after = valid_after.to_i
      @valid_until = valid_until ? valid_until.to_i : (valid_for ? Time.now.to_i + valid_for : 0)
      @ledger_bounds = ledger_bounds
      @extra_signers = extra_signers
      @soroban_data = soroban_data
      @operations = []
    end

    def build
      raise InvalidInput, "Add at least one operation" if operations.empty?
      raise InvalidInput, "A transaction holds at most #{XDR::MAX_OPS_PER_TX} operations" if operations.length > XDR::MAX_OPS_PER_TX

      if operations.length > 1 && operations.any? { |op| Transaction::CONTRACT_OPERATIONS.include?(op.body.switch) }
        raise InvalidInput, "A contract call must be the only operation in its transaction"
      end

      resource_fee = @soroban_data ? @soroban_data.resource_fee : 0
      tx = XDR::Transaction.new(
        source_account: @source.to_muxed_account,
        fee: (@fee * operations.length) + resource_fee,
        seq_num: @sequence + 1,
        cond: preconditions,
        memo: Transaction.memo(@memo),
        operations: operations.dup,
        ext: @soroban_data ? XDR::TransactionExt.new(1, @soroban_data) : XDR::TransactionExt.new(0)
      )
      Transaction.new(tx, @network)
    end

    private

    def preconditions
      times = XDR::TimeBounds.new(min_time: @valid_after, max_time: @valid_until)
      if @ledger_bounds.nil? && @extra_signers.empty?
        return XDR::Preconditions.new(:precond_none) if @valid_after.zero? && @valid_until.zero?

        return XDR::Preconditions.new(:precond_time, times)
      end

      ledgers = @ledger_bounds && XDR::LedgerBounds.new(min_ledger: @ledger_bounds.begin.to_i, max_ledger: @ledger_bounds.end.to_i)
      XDR::Preconditions.new(:precond_v2, XDR::PreconditionsV2.new(
                                            time_bounds: times, ledger_bounds: ledgers, min_seq_age: 0, min_seq_ledger_gap: 0,
                                            extra_signers: @extra_signers.map { |key| signer_key(key) }
                                          ))
    end
  end

  # What every signable transaction shares.
  module Signable
    attr_reader :network, :signatures

    # The bytes that are hashed and signed. They start with the network's ID.
    def signature_base
      XDR::TransactionSignaturePayload.new(network_id: network.id, tagged_transaction: tagged).to_xdr
    end

    def hash_bytes = Orrery.sha256(signature_base)

    # The transaction's hash as shown in explorers. It does not change when signed.
    def id = hash_bytes.unpack1("H*")

    def sign(*keys)
      keys.each do |key|
        signature = key.sign_decorated(hash_bytes)
        @signatures << signature unless @signatures.include?(signature)
      end
      self
    end

    def signed_by?(key)
      key = KeyPair.from_address(key) unless key.is_a?(KeyPair)
      signatures.any? { |item| item.hint == key.hint && key.verify(item.signature, hash_bytes) }
    end

    def to_xdr = envelope.to_xdr
    def to_base64 = envelope.to_base64
    def inspect = "#<#{self.class} #{id} #{signatures.length} signatures>"
  end

  # A finished transaction, ready to sign and send.
  class Transaction
    include Signable

    CONTRACT_OPERATIONS = %i[invoke_host_function extend_footprint_ttl restore_footprint].freeze

    attr_reader :tx

    # @param value [String, Integer, XDR::Memo, nil] text up to 28 bytes, or a number
    # @return [XDR::Memo]
    def self.memo(value)
      case value
      when nil then XDR::Memo.new(:memo_none)
      when XDR::Memo then value
      when Integer
        raise InvalidInput, "A number memo is between 0 and 2**64 - 1" unless XDR::UHYPER.range.cover?(value)

        XDR::Memo.new(:memo_id, value)
      else
        raise InvalidInput, "A text memo is at most 28 bytes" if value.to_s.bytesize > 28

        XDR::Memo.new(:memo_text, value.to_s)
      end
    end

    # Reads the base64 form that wallets and APIs pass around.
    # @return [Transaction, FeeBumpTransaction]
    def self.from_base64(text, network: Network::MAINNET)
      envelope = XDR::TransactionEnvelope.from_base64(text)
      case envelope.switch
      when :envelope_type_tx then new(envelope.v1.tx, network, envelope.v1.signatures)
      when :envelope_type_tx_fee_bump
        inner = envelope.fee_bump.tx.inner_tx.v1
        FeeBumpTransaction.new(new(inner.tx, network, inner.signatures), envelope.fee_bump.tx, envelope.fee_bump.signatures)
      when :envelope_type_tx_v0 then new(upgrade(envelope.v0.tx), network, envelope.v0.signatures)
      end
    end

    # The oldest format signs exactly like the current one, so it is read as one.
    def self.upgrade(old)
      conditions = old.time_bounds ? XDR::Preconditions.new(:precond_time, old.time_bounds) : XDR::Preconditions.new(:precond_none)
      XDR::Transaction.new(
        source_account: XDR::MuxedAccount.new(:key_type_ed25519, old.source_account_ed25519),
        fee: old.fee, seq_num: old.seq_num, cond: conditions, memo: old.memo, operations: old.operations,
        ext: XDR::TransactionExt.new(0)
      )
    end
    private_class_method :upgrade

    def initialize(tx, network, signatures = [])
      @tx = tx
      @network = network
      @signatures = signatures.dup
    end

    def source = Address.from_xdr(tx.source_account)

    # The G address that pays the fee.
    def payer = source.base
    def sequence = tx.seq_num
    def operations = tx.operations

    # The most this can cost, in stroops.
    def fee = tx.fee

    # The accounts that must be asked whether they need a memo (SEP-29). An M
    # address already says who the money is for.
    # @return [Array<String>]
    def receivers_without_memo
      return [] unless tx.memo.switch == :memo_none

      operations.filter_map do |operation|
        value = operation.body.value
        to = case operation.body.switch
             when :payment, :path_payment_strict_receive, :path_payment_strict_send then Address.from_xdr(value.destination)
             when :account_merge then Address.from_xdr(value)
             end
        to.to_s if to&.account?
      end.uniq
    end

    def contract_call? = operations.any? { |op| CONTRACT_OPERATIONS.include?(op.body.switch) }

    # The contract function this calls, or nil when it does something else.
    # @return [Hash, nil] with contract, function and arguments
    def call
      operation = operations.first&.body
      return unless operation&.switch == :invoke_host_function

      target = operation.value.host_function
      return unless target.switch == :host_function_type_invoke_contract

      { contract: Address.from_xdr(target.value.contract_address), function: target.value.function_name.to_sym,
        arguments: target.value.args.map { |value| Val.to_ruby(value) } }
    end

    def envelope
      XDR::TransactionEnvelope.new(:envelope_type_tx, XDR::TransactionV1Envelope.new(tx: tx, signatures: signatures))
    end

    # Lets another account pay the fee, or raises the fee of a stuck transaction.
    # @param fee [Integer] the most to pay per operation, in stroops
    def fee_bump(payer:, fee:)
      resource_fee = tx.ext.switch == 1 ? tx.ext.soroban_data.resource_fee : 0
      own = (self.fee - resource_fee) / operations.length
      raise InvalidInput, "The new fee must be at least #{own} stroops per operation" if fee < own

      inner = XDR::TransactionV1Envelope.new(tx: tx, signatures: signatures)
      bump = XDR::FeeBumpTransaction.new(
        fee_source: Address.parse(payer).to_muxed_account,
        # The wrapper itself counts as one more operation.
        fee: (fee * (operations.length + 1)) + resource_fee,
        inner_tx: XDR::FeeBumpTransactionInnerTx.new(:envelope_type_tx, inner),
        ext: XDR::FeeBumpTransactionExt.new(0)
      )
      FeeBumpTransaction.new(self, bump)
    end

    private

    def tagged = XDR::TransactionSignaturePayloadTaggedTransaction.new(:envelope_type_tx, tx)
  end

  # A transaction whose fee is paid by someone else.
  class FeeBumpTransaction
    include Signable

    attr_reader :inner, :tx

    def initialize(inner, tx, signatures = [])
      @inner = inner
      @tx = tx
      @network = inner.network
      @signatures = signatures.dup
    end

    def fee = tx.fee
    def call = inner.call
    def receivers_without_memo = inner.receivers_without_memo
    def fee_source = Address.from_xdr(tx.fee_source)
    def payer = fee_source.base

    def envelope
      XDR::TransactionEnvelope.new(:envelope_type_tx_fee_bump,
                                   XDR::FeeBumpTransactionEnvelope.new(tx: tx, signatures: signatures))
    end

    private

    def tagged = XDR::TransactionSignaturePayloadTaggedTransaction.new(:envelope_type_tx_fee_bump, tx)
  end
end
