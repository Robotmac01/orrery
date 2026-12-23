# frozen_string_literal: true

require "time"

module Orrery
  # What came into and went out of an account, ready for a spreadsheet.
  #
  #   statement = Orrery::Horizon.new.statement(account: "G...", since: "2026-01-01")
  #   File.write("statement.csv", statement.to_csv)
  #
  # It lists payments, new accounts, merged accounts, swaps by path payment, and
  # tokens moved by contracts. Fees and trades from open offers are not payments,
  # so the rows do not add up to the balance on their own.
  class Statement
    include Enumerable

    # One change to the balance. `amount` is text, and starts with - when it left.
    Row = ::Struct.new(:time, :amount, :asset, :issuer, :other_party, :memo, :kind, :transaction, keyword_init: true)

    HEADINGS = ["Time (UTC)", "Amount", "Asset", "Issuer", "Other party", "Memo", "Kind", "Transaction"].freeze
    KINDS = { "payment" => "payment", "create_account" => "new account", "account_merge" => "merged account",
              "path_payment_strict_send" => "swap", "path_payment_strict_receive" => "swap",
              "path_payment" => "swap", "invoke_host_function" => "contract" }.freeze

    attr_reader :account, :rows

    # @param records [Enumerable<Hash>] payments as Horizon gives them
    def initialize(account, records, horizon: nil)
      @account = Address.parse(account).base.to_s
      @horizon = horizon
      @rows = records.flat_map { |record| read(record) }.to_a
    end

    def each(&) = rows.each(&)
    def length = rows.length

    # The sum of each asset's rows, as exact text.
    def totals
      rows.group_by { |row| [row.asset, row.issuer].compact.join(":") }
          .transform_values { |group| Amount.format(group.sum { |row| Amount.to_units(row.amount) }) }
    end

    def to_csv
      require "csv"
      CSV.generate do |csv|
        csv << HEADINGS
        rows.each do |row|
          csv << [row.time.strftime("%Y-%m-%d %H:%M:%S"), row.amount, *row.to_a.drop(2).map { |value| safe(value) }]
        end
      end
    end

    def inspect = "#<Orrery::Statement #{account} #{length} rows>"

    private

    # Anyone can send a memo, and spreadsheets run text that starts like a formula.
    def safe(value) = value.to_s.match?(/\A\s*[=+\-@\t\r]/) ? "'#{value}" : value

    def read(record)
      return [] if record["transaction_successful"] == false

      movements(record).flat_map do |from, to, sent, received|
        [[from, to, "-", sent], [to, from, "", received]].filter_map do |mine, other, sign, (amount, asset, issuer)|
          next unless mine == account

          Row.new(time: Time.iso8601(record["created_at"]).utc, amount: "#{sign}#{Amount.format(Amount.stroops(amount))}",
                  asset: asset, issuer: issuer, other_party: other, memo: record.dig("transaction", "memo"),
                  kind: KINDS.fetch(record["type"], record["type"]), transaction: record["transaction_hash"])
        end
      end
    end

    # Each movement is [from, to, what left, what arrived]. Only a swap has two different sides.
    def movements(record)
      case record["type"]
      when "create_account" then [same(record["funder"], record["account"], [record["starting_balance"], "XLM", nil])]
      when "payment" then [same(record["from"], record["to"], [record["amount"], *asset(record)])]
      when /\Apath_payment/
        [[record["from"], record["to"], [record["source_amount"], *asset(record, "source_")], [record["amount"], *asset(record)]]]
      when "account_merge" then [same(record["account"], record["into"], [merged(record), "XLM", nil])]
      when "invoke_host_function"
        (record["asset_balance_changes"] || []).map { |change| same(change["from"], change["to"], [change["amount"], *asset(change)]) }
      else []
      end
    end

    def same(from, to, value) = [from, to, value, value]

    def asset(record, prefix = "")
      record["#{prefix}asset_type"] == "native" ? ["XLM", nil] : [record["#{prefix}asset_code"], record["#{prefix}asset_issuer"]]
    end

    # Horizon leaves the amount of a merge out of the record, but not out of its effects.
    def merged(record)
      raise InvalidInput, "The amount of a merged account has to be looked up. Use Horizon#statement." unless @horizon

      effect = @horizon.effects(operation: record["id"], limit: 200).find { |item| item["type"] == "account_credited" }
      effect ? effect["amount"] : "0"
    end
  end
end
