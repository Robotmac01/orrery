# frozen_string_literal: true

# Payment links (SEP-7), compared both ways with JavaScript.
#   ruby payment_links.rb make          links made here, each with its QR code
#   ruby payment_links.rb read FILE     links made in JavaScript, checked here
$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "orrery"
include Orrery

KEY = KeyPair.from_seed("\x01" * 32)
OTHER = KeyPair.from_seed("\x02" * 32)

if ARGV.first == "make"
  usd = "USD:#{OTHER.address}"
  links = [{ to: KEY }, { to: KEY, amount: "10.5", asset: usd, memo: "Invoice 42 & more", message: "50% off, naïve 日本" },
           { to: KEY, amount: "922337203685.4775807", memo: 2**64 - 1, callback: "https://example.com/pay?id=1&x=2" },
           { to: Address.muxed(KEY, 9), memo: XDR::Memo.new(:memo_hash, "\xFF".b * 32) }]
  puts JSON.generate(links.map do |fields|
    link = PaymentLink.new(**fields).sign(KEY, domain: "example.com")
    { text: link.to_s, key: KEY.address, to: link.to.to_s, amount: link.amount, message: link.message, code: link.asset.native? ? nil : link.asset.code,
      callback: link.callback, png: [link.png].pack("m0") }
  end)
else
  cases = JSON.parse(File.read(ARGV[1]))
  cases.each do |item|
    link = PaymentLink.parse(item["text"])
    right = link.signed_by?(OTHER) && !link.signed_by?(KEY) &&
            [link.to.to_s, link.amount, link.memo, link.message] == item.values_at("to", "amount", "memo", "message")
    abort "#{item["text"]} was read wrongly" unless right
  end
  puts "#{cases.length} payment links signed with the JavaScript SDK read and proven here"
end
