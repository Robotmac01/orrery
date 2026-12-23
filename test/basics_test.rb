# frozen_string_literal: true

require_relative "helper"

class BasicsTest < Minitest::Test
  include Orrery

  SECRET = StrKey.encode(:secret, "\x01" * 32)

  # RFC 8032, section 7.1, test 2.
  def test_signs_like_the_standard_says
    key = KeyPair.from_seed(["4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb"].pack("H*"))
    assert_equal "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", key.public_key.unpack1("H*")
    signature = key.sign("\x72")
    assert_equal "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da" \
                 "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00", signature.unpack1("H*")
    assert key.verify(signature, "\x72")
    refute key.verify(signature, "\x73")
    refute key.verify("short", "\x72")
  end

  # The examples published in SEP-23.
  def test_reads_the_official_address_examples
    good = {
      "GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ" => :account,
      "MA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUAAAAAAAAAAAACJUQ" => :muxed_account,
      "PA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUAAAAAQACAQDAQCQMBYIBEFAWDANBYHRAEISCMKBKFQXDAMRUGY4DUPB6IBZGM" => :signed_payload,
      "CA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUWDA" => :contract
    }
    good.each do |text, kind|
      assert_equal kind, StrKey.decode(text).first
      assert_equal text, StrKey.encode(*StrKey.decode(text))
    end
  end

  def test_refuses_the_official_bad_examples
    %w[
      GAAAAAAAACGC6
      MA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUAAAAAAAAAAAACJUR
      GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZA
      GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUACUSI
      G47QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVP2I
      MA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVAAAAAAAAAAAAAJLKA
      M47QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUAAAAAAAAAAAACJUQ
      PA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUAAAAAQACAQDAQCQMBYIBEFAWDANBYHRAEISCMKBKFQXDAMRUGY4DUPB6IAAAAAAAAPM
    ].each { |text| refute StrKey.valid?(text), text }
  end

  def test_one_wrong_letter_is_always_caught
    address = KeyPair.from_secret(SECRET).address
    address.each_char.with_index do |char, index|
      changed = address.dup
      changed[index] = char == "A" ? "B" : "A"
      refute StrKey.valid?(changed)
    end
  end

  def test_secrets_never_leak_into_errors_or_logs
    broken = "#{SECRET[0..-2]}#{SECRET[-1] == "A" ? "B" : "A"}"
    error = assert_raises(InvalidInput) { KeyPair.from_secret(broken) }
    refute_includes error.message, broken[1..10]
    error = assert_raises(InvalidInput) { Address.parse(SECRET) }
    refute_includes error.message, SECRET
    refute_includes KeyPair.from_secret(SECRET).inspect, SECRET
  end

  def test_amounts_are_exact
    assert_equal 105_000_000, Amount.stroops("10.5")
    assert_equal 1, Amount.stroops("0.0000001")
    assert_equal 2**63 - 1, Amount.stroops("922337203685.4775807")
    assert_equal "922337203685.4775807", Amount.format(2**63 - 1)
    assert_equal "-0.5", Amount.format(-5_000_000)
    assert_equal "3", Amount.format(30_000_000)
    ["0.00000001", "-1", "1e5", "ten", "", "1.", "922337203685.4775808", 0.1, nil].each do |bad|
      assert_raises(InvalidInput, bad.inspect) { Amount.stroops(bad) }
    end
  end

  def test_prices_become_the_closest_fraction
    assert_equal({ n: 1, d: 4 }, Amount.price("0.25").to_h)
    price = Amount.price("3.14159265358979323846")
    assert_operator (price.n.to_r / price.d - "3.14159265358979323846".to_r).abs, :<, 1r / 10**15
    assert_raises(InvalidInput) { Amount.price("0") }
    assert_raises(InvalidInput) { Amount.price("0.00000000001") }
  end

  def test_hostile_data_is_refused
    type = XDR::SCVal
    assert_raises(XDR::Error) { type.from_xdr("") }
    assert_raises(XDR::Error, "leftover bytes") { type.from_xdr("#{Val.void.to_xdr}\0\0\0\0") }
    assert_raises(XDR::Error, "unknown kind") { type.from_xdr([999].pack("N")) }
    assert_raises(XDR::Error, "false length") { type.from_xdr([13, 2**32 - 1].pack("NN")) }
    assert_raises(XDR::Error, "false list length") { type.from_xdr([16, 1, 2**31].pack("NNN")) }
    assert_raises(XDR::Error, "dirty padding") { type.from_xdr([13, 1, 0x41000001].pack("NNN")) }
    assert_raises(XDR::Error, "bottomless nesting") { type.from_xdr([16, 1, 1].pack("NNN") * 5000) }
    assert_raises(XDR::Error, "not base64") { type.from_base64("%%%") }
  end

  def test_map_keys_are_put_in_network_order
    map = Val.map([[Val.symbol(:b), Val.void], [Val.symbol(:a), Val.void], [Val.symbol(:B), Val.void]])
    assert_equal %w[B a b], map.value.map { |entry| entry.key.sym }
    assert_raises(InvalidInput) { Val.map([[Val.symbol(:a), Val.void]] * 2) }
    numbers = [5, -(2**100), 2**100, 0].map { |n| [Val.i128(n), Val.void] }
    assert_equal [-(2**100), 0, 5, 2**100], Val.to_ruby(Val.map(numbers)).keys
  end
end
