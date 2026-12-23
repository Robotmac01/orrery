# frozen_string_literal: true

require_relative "helper"

class PaymentLinkTest < Minitest::Test
  include Orrery
  A = Build::KEY.address
  USD = "USD:#{Build::OTHER.address}"

  # The example signature printed in the SEP-7 standard.
  EXAMPLE = "web+stellar:pay?destination=GCALNQQBXAPZ2WIRSDDBMSTAKCUH5SG6U76YBFLQLIXJTF7FE5AX7AOO&amount=120.1234567" \
            "&memo=skdjfasf&memo_type=MEMO_TEXT&msg=pay%20me%20with%20lumens&origin_domain=someDomain.com" \
            "&signature=tbsLtlK%2FfouvRWk2UWFP47yHYeI1g1NEC%2FfEQvuXG6V8P%2BbeLxplYbOVtTk1g94Wp97cHZ3pVJy%2FtZNYobl3Cw%3D%3D"
  EXAMPLE_KEY = "GD7ACHBPHSC5OJMJZZBXA7Z5IAUFTH6E6XVLNBPASDQYJ7LO5UIYBDQW"

  def website(key) = Object.new.tap { |web| web.define_singleton_method(:request) { |*, **| HTTP::Answer.new(200, key ? "URI_REQUEST_SIGNING_KEY = \"#{key}\"" : "") } }
  def refused(text = nil, &) = assert_raises(InvalidInput, text, &)

  def test_the_standards_own_example
    link = PaymentLink.parse(EXAMPLE)
    assert link.signed_by?(EXAMPLE_KEY)
    assert_equal ["120.1234567", "skdjfasf", "pay me with lumens", "someDomain.com"], [link.amount, link.memo, link.message, link.domain]
    assert_equal EXAMPLE, link.to_s
    assert_equal EXAMPLE.sub(/&origin_domain.*/, ""), PaymentLink.new(to: link.to, amount: link.amount, memo: link.memo, message: link.message).to_s
  end

  def test_everything_survives_being_written_and_read
    hash = XDR::Memo.new(:memo_hash, "\xFF\x00&=".b.ljust(32, "%"))
    [{ to: A }, { to: Address.muxed(A, 7), amount: "0.0000001" }, { to: A, amount: 5, asset: USD, memo: 2**64 - 1 },
     { to: A, memo: "a&b=c+d é", message: "50% off & more, naïve 日本" }, { to: A, memo: hash, network: Network::TESTNET },
     { to: A, callback: "https://example.com/pay?id=1&x=%20" }].each do |fields|
      link = PaymentLink.new(**fields)
      read = PaymentLink.parse(link.to_s)
      %i[to amount asset memo message callback].each { |name| assert_equal [name, link.send(name)], [name, read.send(name)] }
      assert_equal link.network.passphrase, read.network.passphrase
      assert_equal link, read
    end
  end

  def test_other_ways_of_writing_a_link
    link = PaymentLink.parse("web+stellar:pay?destination=#{A}&memo=Order+%26+7&msg=a%2Bb")
    assert_equal ["Order & 7", "a+b"], [link.memo, link.message]
    loose = EXAMPLE.sub(/signature=.*/) { |text| text.gsub("%2B", "+").gsub("%2F", "/").gsub("%3D", "=") }
    assert PaymentLink.parse(loose).signed_by?(EXAMPLE_KEY)
  end

  def test_only_the_website_itself_can_prove_a_link
    link = PaymentLink.new(to: A, amount: "10").sign(Build::KEY, domain: "Example.com")
    assert_equal "example.com", PaymentLink.parse(link.to_s).verify(http: website(A))
    changed = PaymentLink.parse(link.to_s.sub("amount=10", "amount=1000"))
    [[changed, A], [link, Build::OTHER.address], [link, nil], [PaymentLink.new(to: A), A]].each do |item, key|
      assert_raises(PaymentLink::Unproven) { item.verify(http: website(key)) }
    end
    assert_raises(PaymentLink::Unproven) { PaymentLink.parse(link.to_s.sub(/signature=.*/, "signature=xx")).verify(http: website(A)) }
  end

  def test_signing_again_replaces_the_old_signature
    twice = PaymentLink.new(to: A).sign(Build::KEY, domain: "one.example").sign(Build::OTHER, domain: "two.example")
    assert_equal 1, twice.to_s.scan("signature=").length
    assert PaymentLink.parse(twice.to_s).signed_by?(Build::OTHER)
  end

  def test_wrong_links_are_refused
    pay = "web+stellar:pay?destination=#{A}"
    ["https://example.com", "web+stellar:tx?xdr=AAAA", "web+stellar:pay?amount=1", "#{pay}&amount=1&amount=2", "#{pay}&amount=0", "#{pay}&amount=-1",
     "#{pay}&asset_code=USD", "#{pay}&memo=x&memo_type=MEMO_ID", "#{pay}&memo=x&memo_type=MEMO_HASH", "#{pay}&memo=x&memo_type=OTHER",
     "#{pay}&signature=a&amount=1", "#{pay}&callback=https%3A%2F%2Fexample.com", "#{pay}&callback=url%3Ajavascript%3A1", "#{pay}&msg=%FF",
     "web+stellar:pay?destination=bob*example.com", "#{pay}&msg=é"].each { |text| refused(text) { PaymentLink.parse(text) } }
    refused { PaymentLink.new(to: A, amount: 0.5) }
    refused { PaymentLink.new(to: A, memo: "a" * 29) }
    refused { PaymentLink.new(to: A, message: "a" * 301) }
    refused { PaymentLink.new(to: A, callback: "http://example.com") }
    refused { PaymentLink.new(to: USDC_CONTRACT) }
  end

  USDC_CONTRACT = "CCW67TSZV3SSS2HXMBQ5JFGCKJNXKZM7UQUWUZPUTHXSTZLEO7SJMI75"

  def test_pictures
    link = PaymentLink.new(to: A, message: "<script>")
    assert link.png(size: 300).start_with?("\x89PNG".b)
    assert_includes link.svg, "<svg"
    refute_includes link.svg, "script"
    refused { PaymentLink.new(to: A, callback: "https://example.com/#{"a" * 3000}").svg }
  end
end
