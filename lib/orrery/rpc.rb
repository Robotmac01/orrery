# frozen_string_literal: true

require "json"

module Orrery
  # Talks to Stellar RPC nodes. If one is down or on the wrong network, the next
  # is tried.
  class RPC
    # Sends one request over HTTP. Any object with the same call method can take
    # its place, which is how the tests and the browser version work.
    class HTTP
      LIMIT = 32 * 1024 * 1024

      def initialize(timeout: 20, headers: {})
        @timeout = timeout
        @headers = headers
      end

      def call(url, body)
        require "net/http"
        uri = URI(url)
        options = { use_ssl: uri.scheme == "https", open_timeout: @timeout, read_timeout: @timeout }
        Net::HTTP.start(uri.host, uri.port, **options) do |http|
          request = Net::HTTP::Post.new(uri, { "Content-Type" => "application/json",
                                               "User-Agent" => "orrery-ruby/#{VERSION}" }.merge(@headers))
          request.body = body
          http.request(request) do |response|
            raise NetworkError, "answered with HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

            text = +""
            response.read_body do |chunk|
              text << chunk
              raise NetworkError, "sent an answer larger than #{LIMIT / 1024 / 1024} MB" if text.bytesize > LIMIT
            end
            return text
          end
        end
      rescue SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError => e
        raise NetworkError, "could not be reached (#{e.class})"
      end
    end

    BUSY = /queue full|retry later|too many requests|rate limit/i

    attr_reader :network, :nodes

    def initialize(network: Network::MAINNET, nodes: network.nodes, transport: HTTP.new)
      raise InvalidInput, "Pass at least one node address" if nodes.empty?

      @network = network
      @nodes = nodes.dup
      @transport = transport
      @checked = {}
    end

    # Calls any method by its official name, for anything not covered below.
    def request(method, params = nil)
      problems = []
      nodes.dup.each do |node|
        check_network(node)
        return post(node, method, params)
      rescue NetworkError => e
        problems << "#{host(node)} #{e.message}"
        # A node that fails goes to the back of the queue.
        nodes.rotate! if nodes.first == node
      end
      raise NetworkError, "No node answered. #{problems.join(". ")}."
    end

    def health = request("getHealth")
    def network_info = request("getNetwork")
    def version_info = request("getVersionInfo")
    def fee_stats = request("getFeeStats")
    def latest_ledger = request("getLatestLedger")

    # @return [Hash{XDR::LedgerKey => XDR::LedgerEntryData}] only the entries that exist
    def ledger_entries(*keys)
      keys = keys.flatten
      keys.each_slice(200).reduce({}) do |found, slice|
        answer = request("getLedgerEntries", { keys: slice.map(&:to_base64) })
        found.merge((answer["entries"] || []).to_h do |entry|
          [XDR::LedgerKey.from_base64(entry["key"]), XDR::LedgerEntryData.from_base64(entry["xdr"])]
        end)
      end
    end

    # Runs a contract call without sending it.
    def simulate(transaction, auth_mode: nil)
      # The newer permission format ties a signature to one address.
      params = { transaction: transaction.to_base64, useUpgradedAuth: true }
      params[:authMode] = auth_mode if auth_mode
      request("simulateTransaction", params)
    end

    def send_transaction(transaction) = request("sendTransaction", { transaction: transaction.to_base64 })
    def transaction(id) = request("getTransaction", { hash: id })

    def transactions(from_ledger: nil, cursor: nil, limit: nil)
      request("getTransactions", page(from_ledger, cursor, limit))
    end

    def ledgers(from_ledger: nil, cursor: nil, limit: nil)
      request("getLedgers", page(from_ledger, cursor, limit))
    end

    def events(filters:, from_ledger: nil, to_ledger: nil, cursor: nil, limit: nil)
      request("getEvents", { filters: filters, endLedger: to_ledger, **page(from_ledger, cursor, limit) }.compact)
    end

    private

    # The network refuses a starting ledger next to a cursor.
    def page(from_ledger, cursor, limit)
      { startLedger: cursor ? nil : from_ledger, pagination: { cursor: cursor, limit: limit }.compact }.compact
    end

    # A node on another network would accept requests and give wrong answers, so
    # each is asked once which network it serves.
    def check_network(node)
      return if @checked[node]

      actual = post(node, "getNetwork", nil)["passphrase"]
      raise NetworkError, "is not on #{network.name}" unless actual == network.passphrase

      @checked[node] = true
    end

    def post(node, method, params)
      body = { jsonrpc: "2.0", id: 1, method: method }
      body[:params] = params if params
      answer = JSON.parse(@transport.call(node, JSON.generate(body)))
      raise NetworkError, "sent something that is not an answer" unless answer.is_a?(Hash)

      if (error = answer["error"])
        # A crowded node says so in an ordinary answer. Another one may have room.
        raise NetworkError, "is too busy" if error["message"].to_s.match?(BUSY)

        raise RPCError.new("#{method} was refused: #{error["message"]}", code: error["code"], data: error["data"])
      end
      raise NetworkError, "sent an empty answer" unless answer["result"].is_a?(Hash)

      answer["result"]
    rescue JSON::ParserError
      raise NetworkError, "sent something that is not JSON"
    end

    # Node addresses can hold access keys, so only the host is ever shown.
    def host(node) = node[%r{\Ahttps?://([^/?#]+)}, 1].to_s.split("@").last || "A node"
  end
end
