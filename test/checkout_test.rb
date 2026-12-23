# frozen_string_literal: true

require_relative "helper"
require_relative "../examples/checkout"

# People copy examples, so the part that decides "paid" is tested like the rest.
class CheckoutTest < Minitest::Test
  SHOP = Build::OTHER.address

  def shop(*payments)
    horizon = Object.new
    horizon.define_singleton_method(:payments) { |**| Struct.new(:all).new(payments.lazy) }
    Checkout.new(SHOP, horizon: horizon)
  end

  def payment(order, **changes)
    code, issuer = Checkout::USDC.split(":")
    { "type" => "payment", "transaction_successful" => true, "to" => SHOP, "amount" => "10.0000000", "asset_type" => "credit_alphanum4",
      "asset_code" => code, "asset_issuer" => issuer, "created_at" => Time.now.utc.iso8601,
      "transaction" => { "memo" => order.number.to_s } }.merge(changes.transform_keys(&:to_s))
  end

  def test_only_the_right_payment_settles_an_order
    order = shop.order("10")
    assert shop(payment(order)).payment_for(order)
    assert shop(payment(order, amount: "10.5")).payment_for(order)
    assert shop(payment(order, type: "path_payment_strict_send")).payment_for(order)
    { "too little" => { amount: "9.9999999" }, "a fake USDC" => { asset_issuer: Build::KEY.address }, "XLM" => { asset_type: "native" },
      "another memo" => { transaction: { "memo" => "1" } }, "no memo" => { transaction: {} }, "failed" => { transaction_successful: false },
      "sent by the shop" => { to: Build::KEY.address }, "older than the order" => { created_at: "2026-01-01T00:00:00Z" } }.each do |name, change|
      assert_nil shop(payment(order, **change)).payment_for(order), name
    end
  end

  def test_the_code_asks_for_exactly_the_order
    order = shop.order("10")
    link = Orrery::PaymentLink.parse(shop.link(order).to_s)
    assert_equal [SHOP, "10", Checkout::USDC, order.number], [link.to.to_s, link.amount, link.asset.to_s, link.memo]
    refute_equal order.number, shop.order("10").number
  end
end
