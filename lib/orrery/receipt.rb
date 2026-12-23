# frozen_string_literal: true

module Orrery
  # What happened to a transaction.
  class Receipt
    # The codes people actually meet, in plain words.
    MEANINGS = {
      tx_too_late: "it expired before the network received it",
      tx_too_early: "it is not valid yet",
      tx_bad_seq: "its sequence number is out of date, usually because another transaction from this account went first",
      tx_bad_auth: "a signature is missing, or it was signed for another network",
      tx_bad_auth_extra: "it carries a signature nobody needed",
      tx_insufficient_balance: "the account would drop below its minimum XLM balance",
      tx_no_account: "the sending account does not exist yet",
      tx_insufficient_fee: "the fee was too low for how busy the network is",
      tx_soroban_invalid: "the contract call's resource limits are not valid",
      payment_underfunded: "the sender does not have enough",
      payment_no_destination: "the receiving account does not exist. Use create_account to open it",
      payment_no_trust: "the receiver has not agreed to hold this asset",
      payment_not_authorized: "the receiver is not allowed to hold this asset",
      payment_line_full: "the receiver's limit for this asset would be passed",
      payment_src_no_trust: "the sender does not hold this asset",
      create_account_underfunded: "the sender does not have enough",
      create_account_low_reserve: "the starting balance is below the network's minimum",
      create_account_already_exist: "that account already exists. Use payment instead",
      change_trust_low_reserve: "there is not enough XLM to cover the reserve for holding another asset",
      change_trust_no_issuer: "the issuing account does not exist",
      change_trust_invalid_limit: "the limit is below what the account already holds",
      invoke_host_function_trapped: "the contract stopped with an error",
      invoke_host_function_resource_limit_exceeded: "the call used more than it had reserved",
      invoke_host_function_insufficient_refundable_fee: "the fee set aside for storage and events was too low",
      invoke_host_function_entry_archived: "some contract data is archived and must be restored first"
    }.freeze

    attr_reader :id, :raw

    def initialize(id, raw, network = Network::MAINNET)
      @id = id
      @raw = raw
      @network = network
    end

    # The parts below are only unpacked when asked for. The last one is large, and
    # most programs never need it.
    def result
      @result ||= raw["resultXdr"] && XDR::TransactionResult.from_base64(raw["resultXdr"])
    end

    # Every change the transaction made to the ledger.
    def meta
      @meta ||= raw["resultMetaXdr"] && XDR::TransactionMeta.from_base64(raw["resultMetaXdr"])
    end

    def success? = raw["status"] == "SUCCESS"
    def ledger = raw["ledger"]
    def time = raw["createdAt"] && Time.at(raw["createdAt"].to_i).utc

    # The transaction as it was sent.
    def transaction
      @transaction ||= raw["envelopeXdr"] && Transaction.from_base64(raw["envelopeXdr"], network: @network)
    end

    # What was really charged, in stroops.
    def fee = result&.fee_charged

    # What the contract returned, as Ruby.
    def value
      soroban = meta && meta.switch >= 3 ? meta.value.soroban_meta : nil
      returned = soroban&.return_value
      returned && Val.to_ruby(returned)
    end

    # Such as [:tx_failed, :payment_underfunded].
    def codes = Receipt.codes(result)

    def explanation = Receipt.explain(codes)

    def inspect = "#<Orrery::Receipt #{id} #{raw["status"]}>"

    class << self
      def codes(result)
        return [] unless result

        inner = result.result
        if %i[tx_fee_bump_inner_success tx_fee_bump_inner_failed].include?(inner.switch)
          pair = inner.value.result.result
          return [pair.switch] + operation_codes(pair.value)
        end
        [inner.switch] + operation_codes(inner.value)
      end

      def explain(codes)
        # The last code is the most specific.
        code = codes.reverse.find { |item| MEANINGS.key?(item) }
        return "Failed because #{MEANINGS[code]} (#{code})." if code

        "Failed with #{codes.empty? ? "no reason given" : codes.join(", ")}."
      end

      private

      def operation_codes(results)
        return [] unless results.is_a?(Array)

        results.filter_map do |item|
          code = item.switch == :op_inner ? item.value.value.switch : item.switch
          code unless code.to_s.end_with?("_success")
        end
      end
    end
  end
end
