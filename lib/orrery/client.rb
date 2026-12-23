# frozen_string_literal: true

module Orrery
  # The front door. It uses Stellar mainnet unless told otherwise.
  #
  #   stellar = Orrery::Client.new
  #   stellar.contract("CCW6...").read(:decimals) # => 7
  class Client
    # An account as it stands now. Balances are text, exact to seven places.
    Account = ::Struct.new(:address, :sequence, :balance, :home_domain, :thresholds, :signers, :entry)

    # Something a contract announced. Topics and value are plain Ruby.
    Event = ::Struct.new(:id, :contract_address, :topics, :value, :ledger, :time, :transaction_id)

    # The most a fee is raised on its own when the network is busy: 0.001 XLM per
    # operation. Pass fee: to go higher.
    FEE_CEILING = 10_000
    # What an account publishes when it needs a memo (SEP-29).
    MEMO_REQUIRED = "config.memo_required"

    attr_reader :network, :rpc

    # @param nodes [Array<String>, String, nil] your own node, or several to fall back on
    def initialize(network: Network::MAINNET, nodes: nil, transport: RPC::HTTP.new)
      @network = network
      @rpc = RPC.new(network: network, nodes: nodes ? Array(nodes) : network.nodes, transport: transport)
    end

    def contract(address, spec: nil) = Contract.new(self, address, spec: spec)

    # The built in contract for an asset such as "XLM" or "USDC:G...".
    def asset_contract(asset) = contract(Asset.parse(asset).contract_address(network))

    def account(address)
      address = Address.parse(address).base
      entry = rpc.ledger_entries(LedgerKeys.account(address)).values.first
      raise NotFound, "#{address} does not exist on #{network.name}" unless entry

      data = entry.account
      master, low, medium, high = data.thresholds.bytes
      Account.new(address.to_s, data.seq_num, Amount.format(data.balance), data.home_domain,
                  { master: master, low: low, medium: medium, high: high },
                  data.signers.to_h { |signer| [signer_text(signer.key), signer.weight] }, data)
    end

    # How much of an asset an account or contract holds, as text. Nothing held is "0".
    def balance(address, asset = "XLM")
      address = Address.parse(address)
      asset = Asset.parse(asset)
      return Amount.format(asset_contract(asset).read(:balance, id: address)) if address.contract?
      return account(address).balance if asset.native?

      entry = rpc.ledger_entries(LedgerKeys.trustline(address.base, asset)).values.first
      entry ? Amount.format(entry.trust_line.balance) : "0"
    end

    # A fee per operation, in stroops, that most recent transactions would have
    # beaten or matched.
    def suggested_fee(contract_call: false)
      stats = rpc.fee_stats.fetch(contract_call ? "sorobanInclusionFee" : "inclusionFee")
      stats["p80"].to_i.clamp(TransactionBuilder::MINIMUM_FEE, FEE_CEILING)
    end

    # Builds a transaction with the right sequence number and a fair fee.
    #
    #   tx = stellar.transaction(key.address) { |t| t.payment(to: "G...", amount: "10") }
    def transaction(source, fee: nil, soroban_data: nil, **options)
      builder = TransactionBuilder.new(source: source, sequence: account(source).sequence, network: network,
                                       fee: fee || suggested_fee(contract_call: !soroban_data.nil?),
                                       soroban_data: soroban_data, **options)
      yield builder
      builder.build
    end

    # Sends a signed transaction and waits until the network decides.
    #
    # @return [Receipt] when it succeeded
    # @raise [TransactionFailed] with the reason in plain words
    # @raise [OutcomeUnknown] when no answer came in time. It may still succeed.
    # @raise [MemoRequired] when the receiver asks for a memo and there is none
    # @param check_memo [Boolean] false sends it anyway
    def submit(transaction, timeout: 60, check_memo: true)
      raise InvalidInput, "Sign the transaction first" if transaction.signatures.empty?

      refuse_missing_memo(transaction) if check_memo
      send_once(transaction)
      receipt = wait_for(transaction.id, timeout: timeout)
      return receipt if receipt.success?

      raise TransactionFailed.new("#{receipt.explanation} #{transaction.id}", hash: transaction.id, result: receipt.result)
    end

    # @return [Receipt, nil] nil when the node has no record of it. Nodes keep
    #   about a week.
    def receipt(id)
      answer = rpc.transaction(id)
      answer["status"] == "NOT_FOUND" ? nil : Receipt.new(id, answer, network)
    end

    # What the whole network did in the last few ledgers, oldest first.
    #
    # @param contract_calls [Boolean] only contract calls. The network lists them
    #   after ordinary payments, so this may read a few thousand transactions.
    # @return [Array<Receipt>]
    def recent(ledgers: 3, limit: 100, contract_calls: false)
      latest = rpc.latest_ledger.fetch("sequence")
      found = []
      cursor = nil
      while found.length < limit
        page = rpc.transactions(from_ledger: [latest - ledgers, 1].max, cursor: cursor, limit: contract_calls ? 200 : [limit - found.length, 200].min)
        receipts = page.fetch("transactions").map { |item| Receipt.new(item["txHash"], item, network) }
        receipts.select! { |receipt| receipt.transaction.call } if contract_calls
        found.concat(receipts)
        following = page["cursor"]
        break if following.nil? || following == cursor || cursor_ledger(following) >= latest

        cursor = following
      end
      found.first(limit)
    end

    def wait_for(id, timeout: 60)
      deadline = now + timeout
      loop do
        found = begin
          receipt(id)
        rescue NetworkError
          nil # The transaction is already on its way, so keep asking.
        end
        return found if found
        if now > deadline
          raise OutcomeUnknown.new("No answer about #{id} after #{timeout} seconds. It may still succeed, so check before sending again.",
                                   transaction_hash: id)
        end

        sleep 1
      end
    end

    # What contracts announced, oldest first.
    #
    # @param topics [Array] match by position. A symbol or value must match, nil matches anything.
    # @param ledgers [Integer] how far back to look. A new ledger closes about every five seconds.
    def events(contract: nil, topics: nil, ledgers: 1000, limit: 100)
      filter = { type: "contract" }
      filter[:contractIds] = Array(contract).map { |address| Address.parse(address).to_s } if contract
      filter[:topics] = [topics.map { |topic| topic.nil? ? "*" : Val.from(topic).to_base64 } + ["**"]] if topics
      latest = rpc.latest_ledger.fetch("sequence")
      found = []
      cursor = nil
      # Nodes search a stretch at a time, so an empty page is not the end.
      while found.length < limit
        page = rpc.events(filters: [filter], from_ledger: [latest - ledgers, 1].max, cursor: cursor, limit: limit - found.length)
        found.concat(page.fetch("events").map { |event| read_event(event) })
        following = page["cursor"]
        break if following.nil? || following == cursor || cursor_ledger(following) >= latest

        cursor = following
      end
      found
    end

    # Node addresses can hold access keys, so they are not printed.
    def inspect = "#<Orrery::Client #{network.name}>"

    private

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def refuse_missing_memo(transaction)
      asked = transaction.receivers_without_memo
      return if asked.empty?

      asked = asked.to_h { |address| [LedgerKeys.data(address, MEMO_REQUIRED), address] }
      wanting = rpc.ledger_entries(*asked.keys).find { |_, entry| entry.data.data_value == "1" }
      raise MemoRequired, asked.fetch(wanting.first) if wanting
    end

    def send_once(transaction)
      attempts = 0
      loop do
        answer = begin
          rpc.send_transaction(transaction)
        rescue NetworkError
          # It may have arrived even though no answer came back.
          return
        end
        case answer["status"]
        # Sending the same transaction twice is harmless: the second is a duplicate.
        when "PENDING", "DUPLICATE" then return
        when "TRY_AGAIN_LATER"
          attempts += 1
          if attempts > 5
            raise NetworkError, "The network is too busy to accept it. Submitting the same signed transaction again is safe."
          end

          sleep attempts
        else
          # Another node may already have accepted it, which looks like an error here.
          return if receipt(transaction.id)

          result = answer["errorResultXdr"] && XDR::TransactionResult.from_base64(answer["errorResultXdr"])
          raise TransactionFailed.new("#{Receipt.explain(Receipt.codes(result))} It was not sent.",
                                      hash: transaction.id, result: result)
        end
      end
    end

    # A cursor begins with a number whose top 32 bits are the ledger.
    def cursor_ledger(cursor) = cursor.split("-").first.to_i >> 32

    def read_event(event)
      Event.new(event["id"], event["contractId"],
                event.fetch("topic").map { |text| Val.to_ruby(XDR::SCVal.from_base64(text)) },
                Val.to_ruby(XDR::SCVal.from_base64(event.fetch("value"))),
                event["ledger"], event["ledgerClosedAt"], event["txHash"])
    end

    def signer_text(key)
      case key.switch
      when :signer_key_type_ed25519 then StrKey.encode(:account, key.value)
      when :signer_key_type_pre_auth_tx then StrKey.encode(:pre_auth_tx, key.value)
      when :signer_key_type_hash_x then StrKey.encode(:hash_x, key.value)
      else
        data = key.value
        padded = data.payload + ("\0" * (-data.payload.bytesize % 4))
        StrKey.encode(:signed_payload, data.ed25519 + [data.payload.bytesize].pack("L>") + padded)
      end
    end
  end
end
