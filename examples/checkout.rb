# frozen_string_literal: true

# A small shop that takes USDC on Stellar mainnet. The buyer scans a code with
# their wallet, and the page says so when the money has arrived.
#
#   gem install orrery
#   SHOP_ADDRESS=G... ruby examples/checkout.rb      then open http://localhost:4567
#
# It needs only your public address. It cannot spend anything, because it never
# sees a secret key.

require "orrery"
require "securerandom"

# Decides whether an order has been paid, from what the network recorded.
class Checkout
  USDC = "USDC:GA5ZSEJYB37JRC5AVCIA5MOP4RHTM335X2KGX3IHOJAPP5RE34K4KZVN"
  Order = Struct.new(:number, :amount, :since)

  attr_reader :address, :asset

  def initialize(address, asset: USDC, horizon: Orrery::Horizon.new)
    @address = Orrery::Address.parse(address).to_s
    @asset = Orrery::Asset.parse(asset)
    @horizon = horizon
  end

  # The number goes in the memo, and is how a payment is matched to its order.
  def order(amount) = Order.new(SecureRandom.random_number(1..2**53), amount, Time.now - 60)

  def link(order) = Orrery::PaymentLink.new(to: address, amount: order.amount, asset: asset, memo: order.number)

  # @return [Hash, nil] the payment that settled this order
  def payment_for(order)
    @horizon.payments(account: address, limit: 20, join: "transactions").all
            .take_while { |payment| Time.iso8601(payment["created_at"]) >= order.since }
            .find { |payment| settles?(order, payment) }
  end

  private

  # Anyone can send any token with any memo, so all of it has to match.
  def settles?(order, payment)
    %w[payment path_payment_strict_send path_payment_strict_receive].include?(payment["type"]) &&
      payment["transaction_successful"] &&
      payment["to"] == address &&
      received(payment) == asset &&
      payment.dig("transaction", "memo") == order.number.to_s &&
      Orrery::Amount.stroops(payment["amount"]) >= Orrery::Amount.stroops(order.amount)
  end

  def received(payment)
    return Orrery::Asset.native if payment["asset_type"] == "native"

    Orrery::Asset.new(payment["asset_code"], payment["asset_issuer"])
  end
end

if $PROGRAM_NAME == __FILE__
  address = ENV["SHOP_ADDRESS"] or abort "Set SHOP_ADDRESS to your Stellar address, which starts with G"

  require "bundler/inline"
  gemfile(true, quiet: true) do
    source "https://rubygems.org"
    gem "orrery"
    gem "sinatra", "~> 4.1"
    gem "rackup"
    gem "puma"
  end
  require "sinatra/base"

  shop = Checkout.new(address)
  begin
    held = Orrery::Horizon.new.account(address)["balances"]
    ready = held.any? { |item| item.values_at("asset_code", "asset_issuer") == [shop.asset.code, shop.asset.issuer] }
    abort "Add #{shop.asset.code} to this account in your wallet first, or payments to it will fail." unless ready
  rescue Orrery::NotFound
    abort "This account does not exist yet. Open it by sending it a few XLM first."
  end

  # Kept in memory to stay short. In a real shop these are rows in your database.
  orders = {}

  app = Class.new(Sinatra::Base) do
    set :port, Integer(ENV.fetch("PORT", 4567))
    set :bind, "127.0.0.1"

    get "/" do
      order = shop.order("1")
      orders[order.number] = order
      redirect "/orders/#{order.number}"
    end

    get "/orders/:number" do
      order = orders[params[:number].to_i] or halt 404, "No such order"
      link = shop.link(order)
      <<~HTML
        <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <title>Pay order #{order.number}</title>
        <body style="font:18px system-ui;max-width:24rem;margin:3rem auto;padding:0 1rem">
        <h1>Pay #{order.amount} #{shop.asset.code}</h1>
        <div style="width:16rem">#{link.svg}</div>
        <p><a href="#{link}">Open in your wallet</a></p>
        <p>If you type it in yourself, the memo must be <b>#{order.number}</b>.</p>
        <p id="state" role="status">Waiting for the payment</p>
        <script>
          const check = async () => {
            const paid = (await (await fetch(location.pathname + "/paid")).text()) === "yes";
            document.getElementById("state").textContent = paid ? "Paid. Thank you." : "Waiting for the payment";
            if (!paid) setTimeout(check, 5000);
          };
          check();
        </script>
      HTML
    end

    get "/orders/:number/paid" do
      content_type :text
      order = orders[params[:number].to_i] or halt 404, "No such order"
      shop.payment_for(order) ? "yes" : "no"
    rescue Orrery::NetworkError
      "no" # Asked again in five seconds.
    end
  end
  app.run!
end
