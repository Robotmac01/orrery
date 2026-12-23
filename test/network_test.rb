# frozen_string_literal: true

require_relative "helper"

class NetworkTest < Minitest::Test
  include Orrery
  B = Build
  V = Orrery::Val
  A = Build::KEY.address

  TOKEN = [
    B.function("balance", { id: B.type(:address) }, B.type(:i128)),
    B.function("transfer", { from: B.type(:address), to: B.type(:address), amount: B.type(:i128) }),
    B.errors("TokenError", { Paused: [4, "Transfers are paused by the owner."] })
  ].freeze
  FEES = { "inclusionFee" => { "p80" => "100" }, "sorobanInclusionFee" => { "p80" => "999999" } }.freeze

  def client(node, **options)
    client = Client.new(transport: node, **options)
    client.define_singleton_method(:sleep) { |_| nil }
    client
  end

  def node(**answers)
    ScriptedNode.new(getLedgerEntries: B.ledger(contracts: { B::CONTRACT => TOKEN, B::INNER => TOKEN }, accounts: { A => 41 }),
                     getFeeStats: FEES, getLatestLedger: { "sequence" => 1000 }, **answers)
  end

  def signed(client) = client.transaction(A) { |t| t.payment(to: B::OTHER.address, amount: "1") }.sign(B::KEY)

  def test_reads_a_contract
    node = node(simulateTransaction: B.simulation(V.i128(7)))
    assert_equal 7, client(node).contract(B::CONTRACT).read(:balance, id: A)
    assert_equal true, node.log.last.last["useUpgradedAuth"]
  end

  def test_a_crowded_node_is_passed_over
    crowded = ->(_, url) { url.include?("one") ? { "error" => { "code" => -32_603, "message" => "preflight queue full; retry later" } } : B.simulation(V.i128(7)) }
    node = node(simulateTransaction: crowded)
    assert_equal 7, client(node, nodes: %w[https://one.example https://two.example]).contract(B::CONTRACT).read(:balance, id: A)
  end

  def test_a_read_can_never_pass_for_a_payment
    node = node(simulateTransaction: B.simulation(V.void, writes: [LedgerKeys.account(A)]))
    error = assert_raises(Error) { client(node).contract(B::CONTRACT).read(:transfer, from: A, to: A, amount: 1) }
    assert_includes error.message, "changes data"
  end

  def refusal(contract)
    event = XDR::DiagnosticEvent.new(in_successful_contract_call: false, event: XDR::ContractEvent.new(
      ext: XDR::ExtensionPoint.new(0), contract_id: Address.parse(contract).payload, type: :diagnostic,
      body: XDR::ContractEventBody.new(0, XDR::ContractEventBodyV0.new(
                                            topics: [V.symbol(:error), XDR::SCVal.new(:scv_error, XDR::SCError.new(:sce_contract, 4))], data: V.void
                                          ))
    ))
    { "error" => "HostError: Error(Contract, #4)\n\nEvent log", "events" => [event.to_base64], "latestLedger" => 1 }
  end

  def test_refused_calls_are_named_after_the_contract_that_refused
    [B::CONTRACT, B::INNER].each do |origin|
      error = assert_raises(ContractError) do
        client(node(simulateTransaction: refusal(origin))).contract(B::CONTRACT).read(:balance, id: A)
      end
      assert_equal [4, :Paused, "Transfers are paused by the owner."], [error.code, error.name, error.explanation]
      assert_includes error.message, origin
    end
  end

  def test_a_missing_contract_is_reported
    error = assert_raises(NotFound) { client(node).contract(StrKey.encode(:contract, "\x55" * 32)).functions }
    assert_includes error.message, "mainnet"
  end

  def test_another_person_can_approve_a_call
    unsigned = XDR::SorobanAuthorizationEntry.new(
      credentials: XDR::SorobanCredentials.new(:soroban_credentials_address_v2, XDR::SorobanAddressCredentials.new(
                                                                                  address: Address.parse(B::OTHER).to_sc_address, nonce: 1, signature_expiration_ledger: 0, signature: V.void
                                                                                )),
      root_invocation: XDR::SorobanAuthorizedInvocation.new(
        sub_invocations: [], function: XDR::SorobanAuthorizedFunction.new(
          :soroban_authorized_function_type_contract_fn,
          XDR::InvokeContractArgs.new(contract_address: Address.parse(B::CONTRACT).to_sc_address, function_name: "transfer", args: [])
        )
      )
    )
    node = node(simulateTransaction: B.simulation(V.void, writes: [LedgerKeys.account(A)], auth: [unsigned]))
    call = client(node).contract(B::CONTRACT).prepare(:transfer, { from: B::OTHER, to: A, amount: 1 }, source: A)
    assert_equal [B::OTHER.address], call.waiting_for.map(&:to_s)
    assert_raises(Error) { call.transaction }
    assert_raises(InvalidInput) { call.authorize(B::KEY) }

    tx = call.authorize(B::OTHER).transaction
    assert_equal "enforce", node.log.rindex { |_, name, _| name == :simulateTransaction }.then { |i| node.log[i].last["authMode"] }
    entry = tx.operations.first.body.value.auth.first
    assert_equal 1100, entry.credentials.value.signature_expiration_ledger
    assert Auth.signed?(entry)
    # The fee is what the network asked for plus a capped inclusion fee.
    assert_equal 5000 + Client::FEE_CEILING, tx.fee
  end

  def test_sends_and_waits
    node = node(sendTransaction: { "status" => "PENDING" },
                getTransaction: [{ "status" => "NOT_FOUND" }, { "status" => "SUCCESS", "ledger" => 9, "resultXdr" => B.result(:tx_success, []) }])
    stellar = client(node)
    tx = signed(stellar)
    assert_equal 42, tx.sequence
    receipt = stellar.submit(tx)
    assert_equal [9, 100, tx.id], [receipt.ledger, receipt.fee, receipt.id]
  end

  def test_rejection_says_why_in_plain_words
    node = node(sendTransaction: { "status" => "ERROR", "errorResultXdr" => B.result(:tx_insufficient_balance) },
                getTransaction: { "status" => "NOT_FOUND" })
    stellar = client(node)
    error = assert_raises(TransactionFailed) { stellar.submit(signed(stellar)) }
    assert_includes error.message, "minimum XLM balance"
    assert_includes error.message, "It was not sent"
  end

  def test_every_explanation_belongs_to_a_real_code
    codes = XDR.constants.map { |name| XDR.const_get(name) }
                         .select { |type| type.is_a?(Class) && type < XDR::Enum && type.to_s.end_with?("ResultCode") }
                         .flat_map { |type| type.members.keys }
    assert_empty Receipt::MEANINGS.keys - codes
  end

  def test_an_accepted_transaction_is_not_reported_as_rejected
    # The first node took it and went quiet. The second sees a used sequence number.
    tries = 0
    send = lambda do |_params, _url|
      (tries += 1) == 1 ? NetworkError.new("timed out") : { "status" => "ERROR", "errorResultXdr" => B.result(:tx_bad_seq) }
    end
    node = node(sendTransaction: send, getTransaction: { "status" => "SUCCESS", "resultXdr" => B.result(:tx_success, []) })
    stellar = client(node)
    assert stellar.submit(signed(stellar)).success?
  end

  def test_silence_is_never_called_failure
    node = node(sendTransaction: NetworkError.new("timed out"), getTransaction: { "status" => "NOT_FOUND" })
    stellar = client(node)
    tx = signed(stellar)
    error = assert_raises(OutcomeUnknown) { stellar.submit(tx, timeout: 0) }
    assert_equal tx.id, error.transaction_hash
    assert_includes error.message, "may still succeed"
  end

  def test_a_failed_payment_names_the_operation_problem
    inner = XDR::OperationResult.new(:op_inner, XDR::OperationResultTr.new(:payment, XDR::PaymentResult.new(:payment_no_trust)))
    node = node(sendTransaction: { "status" => "PENDING" },
                getTransaction: { "status" => "FAILED", "resultXdr" => B.result(:tx_failed, [inner]) })
    stellar = client(node)
    error = assert_raises(TransactionFailed) { stellar.submit(signed(stellar)) }
    assert_includes error.message, "the receiver has not agreed to hold this asset"
  end

  def test_moves_to_the_next_node
    node = node(getHealth: ->(_params, url) { url.include?("one") ? NetworkError.new("could not be reached") : { "status" => "healthy" } })
    stellar = client(node, nodes: ["https://one.example/v1/SECRET", "https://two.example"])
    assert_equal "healthy", stellar.rpc.health["status"]
  end

  def test_a_node_on_the_wrong_network_is_never_used
    node = ScriptedNode.new(passphrase: Network::TESTNET.passphrase, getHealth: { "status" => "healthy" })
    error = assert_raises(NetworkError) { client(node, nodes: "https://key.example/v1/SECRET").rpc.health }
    assert_includes error.message, "key.example is not on mainnet"
    refute_includes error.message, "SECRET"
    assert_equal 0, node.calls[:getHealth]
  end

  def test_a_refusal_is_not_retried_elsewhere
    node = ScriptedNode.new(getHealth: { "error" => { "code" => -32_600, "message" => "startLedger must be positive" } })
    assert_raises(RPCError) { client(node).rpc.health }
    assert_equal 1, node.calls[:getHealth]
  end

  def test_events_are_followed_across_empty_pages
    event = { "id" => "1", "contractId" => B::CONTRACT, "topic" => [V.symbol(:transfer).to_base64], "value" => V.i128(5).to_base64, "ledger" => 990 }
    pages = [{ "events" => [], "cursor" => "#{500 << 32}-0" }, { "events" => [event], "cursor" => "#{1000 << 32}-0" }]
    node = node(getEvents: pages)
    found = client(node).contract(B::CONTRACT).events(topics: [:transfer])
    assert_equal [[:transfer], 5], [found.first.topics, found.first.value]
    first, second = node.log.select { |_, name, _| name == :getEvents }.map(&:last)
    assert_equal 1, first["startLedger"]
    refute second.key?("startLedger")
  end

  def test_shows_what_a_transaction_called
    build = TransactionBuilder.new(source: A, sequence: 1)
    build.invoke_contract(contract: B::CONTRACT, function: :transfer, arguments: [V.address(A), V.i128(5)])
    item = { "txHash" => "aa", "status" => "SUCCESS", "envelopeXdr" => build.build.to_base64 }
    payment = item.merge("envelopeXdr" => signed(client(node)).to_base64)
    pages = [{ "transactions" => [payment], "cursor" => (998 << 32).to_s }, { "transactions" => [payment, item], "cursor" => (1000 << 32).to_s }]
    found = client(node(getTransactions: pages)).recent(contract_calls: true)
    assert_equal 1, found.length
    found = found.first
    assert_equal({ contract: Address.parse(B::CONTRACT), function: :transfer, arguments: [Address.parse(A), 5] }, found.transaction.call)
    assert_nil TransactionBuilder.new(source: A, sequence: 1).payment(to: A, amount: "1").build.call
  end

  def test_balances
    stellar = client(node)
    assert_equal "10.5", stellar.balance(A)
    assert_equal "0", stellar.balance(A, "USDC:#{B::OTHER.address}")
    assert_raises(NotFound) { stellar.balance(B::OTHER.address) }
  end

  def test_transactions_guard_against_costly_mistakes
    build = ->(**options, &block) { TransactionBuilder.new(source: A, sequence: 1, **options).tap(&block).build }
    pay = ->(t) { t.payment(to: B::OTHER.address, amount: "1") }
    assert_raises(InvalidInput) { build.call { nil } }
    assert_raises(InvalidInput) { build.call(fee: 1, &pay) }
    assert_raises(InvalidInput) { build.call(memo: "x" * 29, &pay) }
    assert_raises(InvalidInput) { build.call { |t| t.payment(to: B::CONTRACT, amount: "1") } }
    assert_raises(InvalidInput) { build.call { |t| t.payment(to: A, amount: "0") } }
    assert_raises(InvalidInput) { build.call { |t| t.payment(to: A, amount: 1.1) } }
    assert_raises(InvalidInput) { build.call { |t| pay.call(t).restore_footprint } }
    # Every transaction expires unless asked not to.
    assert_in_delta Time.now.to_i + 300, build.call(&pay).tx.cond.value.max_time, 5
  end

  def test_signatures_belong_to_one_network
    build = lambda do |network|
      TransactionBuilder.new(source: A, sequence: 1, network: network, valid_for: nil).payment(to: A, amount: "1").build
    end
    main = build.call(Network::MAINNET).sign(B::KEY)
    refute_equal main.id, build.call(Network::TESTNET).id
    read = Transaction.from_base64(main.to_base64)
    assert read.signed_by?(A)
    refute read.signed_by?(B::OTHER)
    refute Transaction.from_base64(main.to_base64, network: Network::TESTNET).signed_by?(A)
    assert_equal 1, main.sign(B::KEY).signatures.length
  end

  # A ledger where the other account asks for a memo, as exchanges do.
  def wanting_a_memo(value = "1")
    plain = B.ledger(accounts: { A => 41 })
    key = LedgerKeys.data(B::OTHER.address, "config.memo_required")
    entry = XDR::LedgerEntryData.new(:data, XDR::DataEntry.new(account_id: B::OTHER.then { |other| Address.parse(other).to_account_id },
                                                               data_name: "config.memo_required", data_value: value, ext: XDR::DataEntryExt.new(0)))
    node(sendTransaction: { "status" => "PENDING" }, getTransaction: { "status" => "SUCCESS", "resultXdr" => B.result(:tx_success, []) },
         getLedgerEntries: lambda do |params, url|
           found = plain.call(params, url)["entries"]
           found << { "key" => key.to_base64, "xdr" => entry.to_base64 } if params["keys"].include?(key.to_base64)
           { "entries" => found }
         end)
  end

  def test_money_is_not_sent_without_a_memo_the_receiver_needs
    to = B::OTHER.address
    usd = "USD:#{A}"
    [->(t) { t.payment(to: to, amount: "1") }, ->(t) { t.account_merge(into: to) },
     ->(t) { t.path_payment_strict_send(to: to, send_asset: "XLM", send_amount: "1", dest_asset: usd, dest_min: "1") },
     ->(t) { t.path_payment_strict_receive(to: to, send_asset: "XLM", send_max: "1", dest_asset: usd, dest_amount: "1") },
     ->(t) { t.payment(to: A, amount: "1").then { t.payment(to: to, amount: "1") } }].each do |pay|
      stellar = client(asking = wanting_a_memo)
      tx = stellar.transaction(A, &pay).sign(B::KEY)
      [tx, tx.fee_bump(payer: A, fee: 200).sign(B::KEY)].each do |item|
        error = assert_raises(MemoRequired) { stellar.submit(item) }
        assert_equal to, error.address
      end
      assert_equal 0, asking.calls[:sendTransaction]
    end
  end

  def test_the_memo_check_lets_everything_else_through
    to = B::OTHER.address
    sent = lambda do |node, memo: nil, receiver: to, **options|
      stellar = client(node)
      stellar.submit(stellar.transaction(A, memo: memo) { |t| t.payment(to: receiver, amount: "1") }.sign(B::KEY), **options)
      node.calls[:sendTransaction]
    end
    assert_equal 1, sent.call(wanting_a_memo, memo: 7)
    assert_equal 1, sent.call(wanting_a_memo, receiver: Address.muxed(to, 7))
    assert_equal 1, sent.call(wanting_a_memo, receiver: A)
    assert_equal 1, sent.call(wanting_a_memo("0"))
    assert_equal 1, sent.call(wanting_a_memo, check_memo: false)
  end
end
