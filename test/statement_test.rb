# frozen_string_literal: true

require_relative "helper"
require "csv"

class StatementTest < Minitest::Test
  include Orrery
  A = Build::KEY.address
  B = Build::OTHER.address

  def record(type, day: 5, memo: nil, **fields)
    { "id" => "1", "type" => type, "created_at" => "2026-03-0#{day}T10:00:00Z", "transaction_successful" => true,
      "transaction_hash" => "ab", "transaction" => { "memo" => memo }.compact, "asset_type" => "native" }.merge(fields.transform_keys(&:to_s))
  end

  def rows(*records) = Statement.new(A, records).map { |row| [row.amount, row.asset, row.other_party] }

  def test_each_kind_of_movement
    usd = { asset_type: "credit_alphanum4", asset_code: "USD", asset_issuer: B }
    assert_equal [["5", "XLM", B]], rows(record("payment", from: B, to: A, amount: "5.0000000"))
    assert_equal [["-5", "USD", B]], rows(record("payment", from: A, to: B, amount: "5.0000000", **usd))
    assert_equal [["-2", "XLM", B]], rows(record("create_account", funder: A, account: B, starting_balance: "2.0000000"))
    swap = record("path_payment_strict_send", from: A, to: A, amount: "9.0000000", source_amount: "3.0000000", source_asset_type: "native", **usd)
    assert_equal [["-3", "XLM", A], ["9", "USD", A]], rows(swap)
    assert_equal [["-3", "XLM", B]], rows(swap.merge("to" => B))
    call = record("invoke_host_function", asset_balance_changes: [{ "asset_type" => "native", "from" => "C1", "to" => A, "amount" => "1.0000000" },
                                                                  { "asset_type" => "native", "from" => "C1", "to" => B, "amount" => "7.0000000" }])
    assert_equal [["1", "XLM", "C1"]], rows(call)
    assert_equal [["-4", "XLM", A], ["4", "XLM", A]], rows(record("payment", from: A, to: A, amount: "4.0000000"))
    assert_empty rows(record("payment", from: B, to: A, amount: "5.0000000", transaction_successful: false), record("something_new"))
  end

  def test_a_memo_cannot_become_a_formula
    memos = ["=HYPERLINK(\"http://evil.example\")", "+1", " =1", "@SUM(1)", "-1", "a,\"b\"\nc"]
    table = CSV.parse(Statement.new(A, memos.map { |memo| record("payment", from: A, to: B, amount: "1.5", memo: memo) }).to_csv, headers: true)
    assert_equal memos.first(5).map { |memo| "'#{memo}" } + [memos.last], table["Memo"]
    assert_equal ["-1.5"], table["Amount"].uniq, "amounts stay numbers"
    assert_equal "2026-03-05 10:00:00", table["Time (UTC)"].first
  end

  def test_totals_are_exact
    list = %w[0.1 0.2].map { |amount| record("payment", from: B, to: A, amount: amount) }
    assert_equal({ "XLM" => "0.3" }, Statement.new(A, list).totals)
  end

  # Stands in for Horizon.
  def horizon(records)
    log = @log = []
    web = Object.new
    web.define_singleton_method(:request) do |_, url, **|
      log << url
      answer = if url.end_with?("example/") then { network_passphrase: Network::MAINNET.passphrase }
               elsif url.include?("/effects") then { _embedded: { records: [{ type: "account_credited", amount: "8.0000000" }] } }
               else { _embedded: { records: url.include?("cursor") ? [] : records }, _links: { next: { href: "https://x.example/payments?cursor=1" } } }
               end
      HTTP::Answer.new(200, JSON.generate(answer))
    end
    Horizon.new(servers: "https://x.example", http: web)
  end

  def test_a_period_is_read_and_no_more
    list = [6, 5, 4, 3].map { |day| record("payment", day: day, from: B, to: A, amount: "#{day}.0000000") }
    assert_equal %w[5 4], horizon(list).statement(account: A, since: "2026-03-04", before: "2026-03-06").map(&:amount)
    assert_equal 2, @log.length, "it stops at the first record that is too old"
    assert_includes @log.last, "join=transactions"
    assert_equal %w[6 5], horizon(list).statement(account: A, since: Time.utc(2026, 3, 5)).map(&:amount)
    assert_raises(InvalidInput) { horizon(list).statement(account: A, since: "last week") }
    horizon(list).statement(account: A, since: "2026-03-04", memos: false)
    refute_includes @log.last, "join"
  end

  def test_the_amount_of_a_merged_account_is_looked_up
    assert_equal ["8"], horizon([record("account_merge", account: B, into: A)]).statement(account: A, since: "2026-01-01").map(&:amount)
  end
end
