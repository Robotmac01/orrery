# frozen_string_literal: true

require "digest"

require_relative "orrery/version"
require_relative "orrery/errors"
require_relative "orrery/xdr/codec"
require_relative "orrery/xdr/generated"
require_relative "orrery/strkey"
require_relative "orrery/address"
require_relative "orrery/keypair"
require_relative "orrery/network"
require_relative "orrery/amount"
require_relative "orrery/asset"
require_relative "orrery/val"
require_relative "orrery/spec"
require_relative "orrery/asset_contract_spec"
require_relative "orrery/operations"
require_relative "orrery/transaction"
require_relative "orrery/auth"
require_relative "orrery/rpc"
require_relative "orrery/receipt"
require_relative "orrery/contract"
require_relative "orrery/client"

# A Ruby toolkit for the Stellar network. Start with Orrery::Client.
module Orrery
  # Loaded when first used, together with the packages they need.
  autoload :HTTP, "orrery/http"
  autoload :Horizon, "orrery/horizon"
  autoload :PaymentLink, "orrery/payment_link"
  autoload :Statement, "orrery/statement"
  autoload :StellarToml, "orrery/stellar_toml"
  autoload :WebAuth, "orrery/web_auth"

  def self.sha256(bytes) = Digest::SHA256.digest(bytes)
end
