# frozen_string_literal: true

require "json"
require "time"
require "uri"
require_relative "http"

module Orrery
  # Horizon keeps the network's full history, which nodes drop after about a week.
  # Records are plain hashes with the names Horizon uses.
  #
  #   horizon = Orrery::Horizon.new
  #   horizon.payments(account: "G...", limit: 50).each { |payment| puts payment["amount"] }
  class Horizon
    SERVERS = { "mainnet" => ["https://horizon.stellar.org", "https://horizon.stellar.lobstr.co"],
                "testnet" => ["https://horizon-testnet.stellar.org"] }.freeze

    # One page of records. It can be looped over, and leads to the pages around it.
    class Page
      include Enumerable

      attr_reader :records

      def initialize(horizon, answer)
        @horizon = horizon
        @records = answer.dig("_embedded", "records") || []
        @links = answer["_links"] || {}
      end

      def each(&) = records.each(&)
      def empty? = records.empty?
      def length = records.length

      # @return [Page, nil] nil at the end
      def next = turn("next")
      def previous = turn("prev")

      # Every record from here on, fetched a page at a time as you go.
      #
      #   horizon.payments(account: "G...").all.first(1000)
      def all
        Enumerator.new do |out|
          page = self
          while page && !page.empty?
            page.each { |record| out << record }
            page = page.next
          end
        end.lazy
      end

      def inspect = "#<Orrery::Horizon::Page #{length} records>"

      private

      def turn(name)
        href = @links.dig(name, "href")
        href && !empty? ? Page.new(@horizon, @horizon.follow(href)) : nil
      end
    end

    # Horizon understood the request and refused it.
    class Refused < Error
      attr_reader :status, :details

      def initialize(message, status:, details: {})
        @status = status
        @details = details
        super(message)
      end
    end

    # Lists that can also be read for one account, ledger and so on.
    #   payments(account: "G...")   ledgers   operations(transaction: "ab12...")
    PARENTS = { account: "accounts", ledger: "ledgers", transaction: "transactions", operation: "operations",
                claimable_balance: "claimable_balances", liquidity_pool: "liquidity_pools", offer: "offers" }.freeze
    LISTS = %i[ledgers transactions operations payments effects offers trades assets claimable_balances
               liquidity_pools].freeze

    attr_reader :network, :servers

    # @param servers [Array<String>, String, nil] your own server, or several to fall back on
    def initialize(network: Network::MAINNET, servers: nil, http: HTTP.new)
      @network = network
      @servers = Array(servers || SERVERS.fetch(network.name)).map { |address| address.chomp("/") }
      raise InvalidInput, "Pass at least one server address" if @servers.empty?

      @http = http
      @checked = {}
    end

    # These are searched instead: Horizon has no such list under an account.
    SEARCHED = { claimable_balances: { account: :claimant }, liquidity_pools: { account: :account } }.freeze

    LISTS.each do |list|
      # @param limit [Integer] records per page, up to 200
      # @param order [Symbol] :desc for newest first, or :asc
      # @param cursor [String] start after this record's paging_token
      define_method(list) do |limit: 20, order: :desc, cursor: nil, **filters|
        filters = filters.to_h { |key, value| [SEARCHED.dig(list, key) || key, value] }
        parent = (filters.keys & PARENTS.keys).first unless SEARCHED.key?(list)
        path = parent ? "/#{PARENTS[parent]}/#{escape(filters.delete(parent))}/#{list}" : "/#{list}"
        page(path, limit: limit, order: order, cursor: cursor, **filters)
      end
    end

    def account(address) = get("/accounts/#{escape(Address.parse(address).base)}")
    def transaction(id) = get("/transactions/#{escape(id)}")
    def operation(id) = get("/operations/#{escape(id)}")
    def ledger(number) = get("/ledgers/#{Integer(number)}")
    def offer(id) = get("/offers/#{escape(id)}")
    def claimable_balance(id) = get("/claimable_balances/#{escape(id)}")
    def liquidity_pool(id) = get("/liquidity_pools/#{escape(id)}")
    def fee_stats = get("/fee_stats")

    # Accounts that share a signer, or hold an asset.
    def accounts(signer: nil, asset: nil, sponsor: nil, limit: 20, order: :desc, cursor: nil)
      page("/accounts", signer: signer&.to_s, asset: asset && Asset.parse(asset).to_s, sponsor: sponsor&.to_s,
                        limit: limit, order: order, cursor: cursor)
    end

    def order_book(selling:, buying:, limit: 20)
      get("/order_book", **asset_fields("selling", selling), **asset_fields("buying", buying), limit: limit)
    end

    # Ways to turn one asset into another for exactly this amount received.
    def paths_to_receive(from:, asset:, amount:)
      get("/paths/strict-receive", source_account: Address.parse(from).base.to_s, **asset_fields("destination", asset),
                                   destination_amount: Amount.format(Amount.stroops(amount)))
        .dig("_embedded", "records")
    end

    # Ways to turn exactly this amount into another asset.
    def paths_to_send(asset:, amount:, to:)
      get("/paths/strict-send", **asset_fields("source", asset), source_amount: Amount.format(Amount.stroops(amount)),
                                destination_assets: Asset.parse(to).to_s)
        .dig("_embedded", "records")
    end

    # What an account received and sent in a period, newest first.
    #
    # @param since [Time, Date, String] such as "2026-01-01", in UTC
    # @param before [Time, Date, String, nil] nil for now
    # @param memos [Boolean] false is much quicker for busy accounts
    # @return [Statement]
    def statement(account:, since:, before: nil, memos: true)
      first = moment(since)
      last = before && moment(before)
      # Horizon only gives memos with the whole transaction, up to a megabyte each.
      size = memos ? { limit: 20, join: "transactions" } : { limit: 200 }
      records = payments(account: Address.parse(account).base, **size).all
      records = records.take_while { |record| Time.iso8601(record["created_at"]) >= first }
      records = records.reject { |record| Time.iso8601(record["created_at"]) >= last } if last
      Statement.new(account, records, horizon: self)
    end

    # Any other address, such as get("/trade_aggregations", base_asset_type: "native", ...).
    def get(path, **query)
      pairs = query.compact
      read(pairs.empty? ? path : "#{path}?#{URI.encode_www_form(pairs)}")
    end

    # Follows a link Horizon gave. Only its path is used, so an answer can never
    # send you to another server.
    def follow(href)
      uri = URI(href.sub(/\{.*\}\z/, ""))
      read([uri.path, uri.query].compact.join("?"))
    end

    # Sends a signed transaction and waits until it is in a ledger.
    #
    # @return [Hash] the transaction as Horizon records it
    # @raise [TransactionFailed] with the reason in plain words
    # @raise [OutcomeUnknown] when no answer came. It may still succeed.
    # @raise [MemoRequired] when the receiver asks for a memo and there is none
    # @param check_memo [Boolean] false sends it anyway
    def submit(transaction, check_memo: true)
      raise InvalidInput, "Sign the transaction first" if transaction.signatures.empty?

      transaction.receivers_without_memo.each { |address| raise MemoRequired, address if needs_memo?(address) } if check_memo
      server = ready_server
      answer = @http.request(:post, "#{server}/transactions", body: URI.encode_www_form(tx: transaction.to_base64),
                                                              headers: { "Content-Type" => "application/x-www-form-urlencoded" })
      return answer.json if answer.ok?

      settle(transaction, answer)
    rescue NetworkError => e
      raise if server.nil? # Nothing was sent.

      raise OutcomeUnknown.new("#{e.message}. #{transaction.id} may still succeed, so check before sending again.",
                               transaction_hash: transaction.id)
    end

    private

    def needs_memo?(address)
      account(address).dig("data", Client::MEMO_REQUIRED) == ["1"].pack("m0")
    rescue NotFound
      false # The payment itself will say that the account does not exist.
    end

    def page(path, **query) = Page.new(self, get(path, **query))

    # A day without a time zone means that day in UTC, on every computer.
    def moment(value)
      return value if value.is_a?(Time)
      return Time.utc(*value.to_s.split("-").map(&:to_i)) if value.to_s.match?(/\A\d{4}-\d\d-\d\d\z/)

      Time.iso8601(value.to_s)
    rescue ArgumentError
      raise InvalidInput, "#{value.inspect} is not a date. Write it like \"2026-01-31\"."
    end

    def escape(value) = URI.encode_www_form_component(value.to_s)

    def asset_fields(prefix, value)
      asset = Asset.parse(value)
      return { "#{prefix}_asset_type": "native" } if asset.native?

      { "#{prefix}_asset_type": asset.code.length <= 4 ? "credit_alphanum4" : "credit_alphanum12",
        "#{prefix}_asset_code": asset.code, "#{prefix}_asset_issuer": asset.issuer }
    end

    def read(target)
      problems = []
      servers.dup.each do |server|
        check_network(server)
        return understand(@http.request(:get, "#{server}#{target}"))
      rescue NetworkError => e
        problems << e.message
        servers.rotate! if servers.first == server
      end
      raise NetworkError, "No Horizon server answered. #{problems.join(". ")}."
    end

    def understand(answer)
      return answer.json if answer.ok?
      # Busy, broken and moved servers are worth asking elsewhere.
      raise NetworkError, "Horizon answered with HTTP #{answer.status}" if answer.status == 429 || answer.status >= 500 || answer.status.between?(300, 399)

      problem = answer.json
      raise NotFound, "Horizon has no record of that on #{network.name}" if answer.status == 404

      field = problem.dig("extras", "invalid_field")
      raise Refused.new(["Horizon refused: #{problem["detail"] || problem["title"]}", field && "Field: #{field}. #{problem.dig("extras", "reason")}"].compact.join(" "),
                        status: answer.status, details: problem)
    end

    def ready_server
      problems = []
      servers.each do |server|
        check_network(server)
        return server
      rescue NetworkError => e
        problems << e.message
      end
      raise NetworkError, "No Horizon server answered. #{problems.join(". ")}."
    end

    def check_network(server)
      return if @checked[server]

      actual = understand(@http.request(:get, "#{server}/"))["network_passphrase"]
      raise NetworkError, "#{URI(server).host} is not on #{network.name}" unless actual == network.passphrase

      @checked[server] = true
    end

    def settle(transaction, answer)
      # It may have been passed on before Horizon gave up, so this is not called a failure.
      raise NetworkError, "Horizon answered with HTTP #{answer.status}" if answer.status >= 500 || answer.status == 429

      problem = answer.json
      codes = problem.dig("extras", "result_codes")
      unless codes
        raise Refused.new("Horizon refused: #{problem["detail"] || problem["title"]}", status: answer.status, details: problem)
      end
      # It may be here already, sent a moment ago, which looks like a used sequence number.
      if codes["transaction"] == "tx_bad_seq" && (known = found(transaction.id))
        return known if known["successful"]
      end

      text = problem.dig("extras", "result_xdr")
      result = text && XDR::TransactionResult.from_base64(text)
      raise TransactionFailed.new("#{Receipt.explain(Receipt.codes(result))} #{transaction.id}", hash: transaction.id, result: result)
    end

    def found(id)
      transaction(id)
    rescue NotFound
      nil
    end
  end
end
