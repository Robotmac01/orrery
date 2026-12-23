# frozen_string_literal: true

module Orrery
  # Which network a signature is for. Its passphrase is mixed into every
  # signature, so one made for a test network is worthless on mainnet.
  class Network
    attr_reader :name, :passphrase, :nodes

    def initialize(name, passphrase, nodes)
      @name = name
      @passphrase = passphrase
      @nodes = nodes.freeze
    end

    def id = @id ||= Orrery.sha256(passphrase)

    # Free public nodes. Heavy users should pass their own node to Client.new.
    MAINNET = new("mainnet", "Public Global Stellar Network ; September 2015",
                  ["https://mainnet.sorobanrpc.com", "https://rpc.lightsail.network",
                   "https://soroban-rpc.mainnet.stellar.gateway.fm"])
    TESTNET = new("testnet", "Test SDF Network ; September 2015", ["https://soroban-testnet.stellar.org"])
  end
end
