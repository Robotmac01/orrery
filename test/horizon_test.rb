# frozen_string_literal: true

require_relative "helper"

class HorizonTest < Minitest::Test
  include Orrery
  A = Build::KEY.address
  ONE = "https://one.example"
  TWO = "https://two.example"

  # Stands in for Horizon servers. The block decides each answer.
  class Script
    include Orrery

    attr_reader :log

    def initialize(passphrase: Network::MAINNET.passphrase, &answer)
      @passphrase = passphrase
      @answer = answer
      @log = []
    end

    def request(verb, url, body: nil, **)
      server = url[%r{\Ahttps://[^/]+}]
      path = url.delete_prefix(server)
      return HTTP::Answer.new(200, JSON.generate(network_passphrase: @passphrase)) if path == "/"

      @log << [verb, server, path, body]
      status, value = @answer.call(verb, server, path)
      raise status if status.is_a?(Exception)

      HTTP::Answer.new(status, value.is_a?(String) ? value : JSON.generate(value))
    end
  end

  def horizon(servers: [ONE, TWO], **options, &) = (@web = Script.new(**options, &)) && Horizon.new(servers: servers, http: @web)
  def paths = @web.log.map { |entry| entry[2] }
  def page(ids, following = nil) = { "_embedded" => { "records" => ids.map { |id| { "id" => id } } }, "_links" => { "next" => { "href" => following } } }
  def payment = TransactionBuilder.new(source: Build::KEY, sequence: 41).payment(to: Build::OTHER.address, amount: "1").build.sign(Build::KEY)

  def test_lists_use_horizons_own_addresses
    horizon = horizon { [200, page([1])] }
    horizon.payments(account: A, limit: 5)
    horizon.operations(transaction: "ab")
    horizon.claimable_balances(account: A, order: :asc)
    horizon.ledgers(cursor: "9")
    assert_equal ["/accounts/#{A}/payments?limit=5&order=desc", "/transactions/ab/operations?limit=20&order=desc",
                  "/claimable_balances?limit=20&order=asc&claimant=#{A}", "/ledgers?limit=20&order=desc&cursor=9"], paths
  end

  def test_pages_follow_one_another_but_never_to_another_server
    horizon = horizon do |_, _, path|
      [200, path.include?("cursor=2") ? page([3]) : path.include?("cursor=3") ? page([]) : page([1, 2], "https://evil.example/payments?cursor=2")]
    end
    assert_equal [1, 2, 3], horizon.payments.all.map { |record| record["id"] }.to_a
    assert_equal [ONE], @web.log.map { |entry| entry[1] }.uniq
  end

  def test_a_busy_or_broken_server_is_passed_over
    horizon = horizon { |_, server, _| server == ONE ? [429, {}] : [200, { "id" => "x" }] }
    assert_equal "x", horizon.account(A)["id"]
    horizon.account(A)
    assert_equal [ONE, TWO, TWO], @web.log.map { |entry| entry[1] }
    assert_raises(NetworkError) { horizon(passphrase: "Other") { [200, {}] }.fee_stats }
    assert_raises(NetworkError) { horizon { [200, "<html>"] }.fee_stats }
  end

  def test_refusals_say_why
    assert_raises(NotFound) { horizon { [404, { "title" => "Resource Missing" }] }.account(A) }
    bad = { "title" => "Bad Request", "detail" => "Invalid.", "extras" => { "invalid_field" => "limit", "reason" => "too big" } }
    error = assert_raises(Horizon::Refused) { horizon { [400, bad] }.payments(limit: 999) }
    assert_includes error.message, "Field: limit. too big"
    assert_equal 1, @web.log.length
  end

  def test_a_failed_payment_is_explained
    code = Build.result(:tx_failed, [XDR::OperationResult.new(:op_inner, XDR::OperationResultTr.new(:payment, XDR::PaymentResult.new(:payment_underfunded)))])
    answer = { "title" => "Transaction Failed", "extras" => { "result_codes" => { "transaction" => "tx_failed" }, "result_xdr" => code } }
    error = assert_raises(TransactionFailed) { horizon { |verb, *| verb == :post ? [400, answer] : [200, {}] }.submit(payment) }
    assert_includes error.message, "payment_underfunded"
  end

  def test_silence_after_sending_is_not_called_failure
    [NetworkError.new("lost"), 504, 503].each do |outcome|
      horizon = horizon do |verb, *|
        next [200, {}] if verb == :get # The receiver, who asks for no memo.

        outcome.is_a?(Integer) ? [outcome, {}] : [outcome]
      end
      error = assert_raises(OutcomeUnknown) { horizon.submit(payment) }
      assert_equal payment.id, error.transaction_hash
      assert_equal 1, @web.log.count { |entry| entry.first == :post }, "it is not sent again on its own"
    end
    offline = horizon(passphrase: "Other") { [200, {}] }
    assert_instance_of NetworkError, assert_raises(NetworkError) { offline.submit(payment) }
  end

  def test_sending_twice_reports_the_first_success
    used = { "extras" => { "result_codes" => { "transaction" => "tx_bad_seq" }, "result_xdr" => Build.result(:tx_bad_seq) } }
    known = horizon { |verb, *| verb == :post ? [400, used] : [200, { "id" => payment.id, "successful" => true }] }
    assert_equal payment.id, known.submit(payment)["id"]
    assert_raises(TransactionFailed) { horizon { |verb, *| verb == :post ? [400, used] : [404, {}] }.submit(payment) }
  end

  def test_amounts_and_assets_are_written_for_horizon
    horizon = horizon { [200, page([])] }
    horizon.paths_to_receive(from: A, asset: "USD:#{A}", amount: "1.5")
    assert_includes paths.last, "destination_asset_type=credit_alphanum4&destination_asset_code=USD&destination_asset_issuer=#{A}&destination_amount=1.5"
    assert_raises(InvalidInput) { horizon.paths_to_receive(from: A, asset: "XLM", amount: 1.5) }
    assert_raises(InvalidInput) { horizon.account("../ledgers") }
  end

  def test_horizon_checks_for_a_needed_memo_too
    data = { "data" => { "config.memo_required" => "MQ==" } }
    asking = horizon { |verb, *| verb == :get ? [200, data] : [200, { "id" => "x" }] }
    assert_raises(MemoRequired) { asking.submit(payment) }
    refute_includes @web.log.map(&:first), :post
    assert_equal "x", asking.submit(payment, check_memo: false)["id"]
    missing = horizon { |verb, *| verb == :get ? [404, {}] : [200, { "id" => "x" }] }
    assert_equal "x", missing.submit(payment)["id"]
  end
end
