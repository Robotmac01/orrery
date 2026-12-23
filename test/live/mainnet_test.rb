# frozen_string_literal: true

require "minitest/autorun"
require "orrery"
require_relative "../../examples/checkout"

# Runs against real Stellar mainnet. No keys, no money and no test network.
# Usage: rake live
class MainnetTest < Minitest::Test
  include Orrery
  def self.test_order = :alpha

  USDC = "USDC:GA5ZSEJYB37JRC5AVCIA5MOP4RHTM335X2KGX3IHOJAPP5RE34K4KZVN"
  STELLAR = Client.new

  def recent
    @@recent ||= begin
      latest = STELLAR.rpc.latest_ledger.fetch("sequence")
      STELLAR.rpc.transactions(from_ledger: latest - 3, limit: 200).fetch("transactions")
    end
  end

  def test_1_reads_the_asset_contracts
    [["XLM", "native"], [USDC, "USDC"]].each do |asset, symbol|
      token = STELLAR.asset_contract(asset)
      assert_equal [7, symbol], [token.read(:decimals), token.read(:symbol)]
      puts "#{symbol} contract #{token.address}: #{token.functions.length} functions"
    end
  end

  # The strongest check there is: rebuild what other people really sent, and get
  # the same bytes, the same hash and a valid signature.
  def test_2_agrees_with_real_transactions
    signed = 0
    recent.each do |item|
      tx = Transaction.from_base64(item["envelopeXdr"])
      assert_equal item["envelopeXdr"], tx.to_base64 unless XDR::TransactionEnvelope.from_base64(item["envelopeXdr"]).switch == :envelope_type_tx_v0
      assert_equal item["txHash"], tx.id
      signed += 1 if tx.signed_by?(tx.payer)
      { "resultXdr" => XDR::TransactionResult, "resultMetaXdr" => XDR::TransactionMeta }.each do |field, type|
        assert_equal item[field], type.from_base64(item[field]).to_base64, "#{field} of #{item["txHash"]}"
      end
    end
    assert_operator recent.length, :>, 20
    assert_operator signed, :>, recent.length / 2
    puts "#{recent.length} real transactions rebuilt byte for byte, #{signed} sender signatures verified"
  end

  def test_3_reads_events_and_interfaces
    events = STELLAR.events(ledgers: 20, limit: 200)
    called = STELLAR.recent(ledgers: 8, limit: 300, contract_calls: true).map { |receipt| receipt.transaction.call.fetch(:contract) }
    addresses = (called.map(&:to_s) + events.map(&:contract_address)).uniq.first(12)
    named = addresses.sum do |address|
      contract = STELLAR.contract(address)
      contract.spec.entries.each { |entry| assert_equal entry.to_xdr, XDR::SCSpecEntry.from_xdr(entry.to_xdr).to_xdr }
      contract.functions.each(&:to_s)
      contract.functions.length
    rescue NotFound, Error => e
      puts "  #{address}: #{e.message}"
      0
    end
    assert_operator named, :>, 30
    puts "#{events.length} events, #{addresses.length} contracts, #{named} functions described"
  end

  def test_4_names_a_real_refusal
    nobody = KeyPair.random.address
    error = assert_raises(ContractError) do
      STELLAR.asset_contract("XLM").prepare(:transfer, { from: USDC.split(":").last, to: nobody, amount: 10**17 }, source: USDC.split(":").last)
    end
    assert error.name, error.message
    puts "Refused: #{error.message}"
  end

  def test_5_prepares_a_real_transfer
    # Any account that sent something a moment ago exists and holds XLM.
    from, to = recent.map { |item| Transaction.from_base64(item["envelopeXdr"]) }.grep(Transaction).map { |tx| tx.source.base.to_s }.uniq.first(2)
    call = STELLAR.asset_contract("XLM").prepare(:transfer, { from: from, to: to, amount: 1 }, source: from)
    assert call.changes_something?
    assert_operator call.resource_fee, :>, 0
    assert_equal 1, call.transaction.operations.length
    puts "A transfer would cost #{Amount.format(call.transaction.fee)} XLM at most. Balance of the sender: #{STELLAR.balance(from)} XLM"
  end

  # A new key has no account, so the network must refuse this. It proves the node
  # understood the transaction and that the reason is explained.
  def test_6_the_network_reads_our_transactions
    key = KeyPair.random
    tx = TransactionBuilder.new(source: key, sequence: 0).payment(to: key.address, amount: "1").build.sign(key)
    error = assert_raises(TransactionFailed) { STELLAR.submit(tx) }
    assert_includes error.message, "tx_no_account"
    puts "Sent and refused as expected: #{error.message}"
  end

  def test_7_horizon_and_the_nodes_agree
    horizon = Horizon.new
    records = horizon.transactions(limit: 50).select { |record| record["successful"] }
    records.each { |record| assert_equal record["hash"], Transaction.from_base64(record["envelope_xdr"]).id }
    # The issuer of USDC rarely sends anything, so both answers are about the same moment.
    issuer = USDC.split(":").last
    assert_equal STELLAR.account(issuer).sequence.to_s, horizon.account(issuer)["sequence"]
    history = horizon.payments(account: issuer, limit: 10).all.first(25).to_a
    assert_equal 25, history.map { |record| record["id"] }.uniq.length
    books = horizon.order_book(selling: "XLM", buying: USDC)
    assert_operator books["bids"].first["price"].to_f, :>, 0
    error = assert_raises(TransactionFailed) do
      key = KeyPair.random
      horizon.submit(TransactionBuilder.new(source: key, sequence: 0).payment(to: key.address, amount: "1").build.sign(key))
    end
    assert_includes error.message, "tx_no_account"
    puts "Horizon: #{records.length} transactions rebuilt, 25 payments over several pages, a payment refused as expected"
  end

  def test_9_makes_a_statement_of_a_busy_account
    horizon = Horizon.new
    # A minute that is already over, so both answers are about the same payments.
    since = Time.now - 90
    before = Time.now - 30
    active = horizon.payments(limit: 200).filter_map { |record| record["from"] }.tally.sort_by(&:last).reverse.map(&:first)
    quick = active.first(10).lazy.map { |one| horizon.statement(account: one, since: since, before: before, memos: false) }.find(&:any?)
    assert quick, "nobody was active"
    busy = quick.account
    statement = horizon.statement(account: busy, since: since, before: before)
    assert_equal statement.map(&:transaction), quick.map(&:transaction)
    refute_empty statement.rows
    assert(statement.all? { |row| row.time >= since && row.time < before })
    lines = statement.to_csv.lines
    assert_operator lines.length, :>, statement.length
    puts "Statement: #{statement.length} rows in one minute for #{busy[0, 6]}..., for example #{lines[1].strip[0, 60]}"
  end

  # Looks for real accounts that ask for a memo among those paid with one, then
  # tries to pay one without it. The key is new, so nothing could be sent anyway.
  def test_a_real_account_that_needs_a_memo_is_recognised
    paid = Horizon.new.payments(limit: 20, join: "transactions").all.first(600)
                  .select { |item| item.dig("transaction", "memo") && item["to"].to_s.start_with?("G") }.map { |item| item["to"] }.uniq
    keys = paid.to_h { |address| [LedgerKeys.data(address, Client::MEMO_REQUIRED), address] }
    found = STELLAR.rpc.ledger_entries(*keys.keys).keys.first
    skip "none of the #{paid.length} accounts just paid asks for a memo" unless found
    key = KeyPair.random
    tx = TransactionBuilder.new(source: key, sequence: 0).payment(to: keys[found], amount: "1").build.sign(key)
    [STELLAR, Horizon.new].each { |way| assert_equal keys[found], assert_raises(MemoRequired) { way.submit(tx) }.address }
    puts "Memo: #{keys[found][0, 6]}... asks for one, and a payment without it was stopped"
  end

  # Treats a payment a stranger made a moment ago as if it settled an order.
  def test_the_shop_example_recognises_a_real_payment
    paid = Horizon.new.payments(limit: 20, join: "transactions").all.first(400).find do |item|
      item["type"] == "payment" && item.dig("transaction", "memo_type") == "id" && item["to"] != item["from"]
    end
    skip "nobody paid with a number memo just now" unless paid
    asset = paid["asset_type"] == "native" ? "XLM" : "#{paid["asset_code"]}:#{paid["asset_issuer"]}"
    shop = Checkout.new(paid["to"], asset: asset)
    order = Checkout::Order.new(paid["transaction"]["memo"].to_i, paid["amount"], Time.iso8601(paid["created_at"]))
    assert_equal paid["transaction"]["memo"], shop.payment_for(order).dig("transaction", "memo")
    order.number += 1
    assert_nil shop.payment_for(order)
    puts "Shop: recognised a real payment of #{paid["amount"]} #{asset[0, 12]} by its memo"
  end

  # Signs in to a real service with a key made a moment ago. No account or money
  # is involved. Services come and go, so any one of these is enough.
  def test_8_signs_in_to_a_real_service
    services = %w[mykobo.co ultracapital.xyz anclap.com cowrie.exchange clickpesa.com connect.clickpesa.com ntokens.com]
    key = KeyPair.random
    done = services.find do |domain|
      token = WebAuth.at(domain).sign_in(key)
      require "jwt"
      claims, = JWT.decode(token, nil, false)
      assert claims["sub"].start_with?(key.address)
      puts "Signed in to #{domain} on mainnet as #{key.address[0, 6]}..., token from #{claims["iss"]}"
      true
    rescue Error, JWT::DecodeError => e
      puts "  #{domain}: #{e.message}"
      false
    end
    assert done, "No service could be reached to sign in to"
  end
end
