# frozen_string_literal: true

require_relative "helper"
require "open3"
require "tmpdir"

# Runs the example as a person would, with a scripted node in place of mainnet.
class FirstPaymentTest < Minitest::Test
  B = Build
  SECRET = B::KEY.secret

  def run_script(*lines, argument: nil)
    Dir.mktmpdir do |folder|
      File.write("#{folder}/stub.rb", <<~RUBY)
        require "minitest"
        module Minitest; def self.autorun; end; end
        require "helper"
        B = Build
        xlm = Orrery::Asset.native.contract_address
        key = Orrery::LedgerKeys.contract_instance(xlm)
        X = Orrery::XDR
        instance = X::LedgerEntryData.new(:contract_data, X::ContractDataEntry.new(
          ext: X::ExtensionPoint.new(0), contract: key.contract_data.contract, key: key.contract_data.key, durability: :persistent,
          val: X::SCVal.new(:scv_contract_instance, X::SCContractInstance.new(executable: X::ContractExecutable.new(:contract_executable_stellar_asset)))))
        base = B.ledger(accounts: { B::KEY.address => 41 })
        NODE = ScriptedNode.new(
          getLedgerEntries: ->(params, url) { found = base.call(params, url); params["keys"].each { |k| found["entries"] << { "key" => k, "xdr" => instance.to_base64 } if k == key.to_base64 }; found },
          getFeeStats: { "inclusionFee" => { "p80" => "100" }, "sorobanInclusionFee" => { "p80" => "100" } },
          simulateTransaction: B.simulation(Orrery::Val.void, writes: [Orrery::LedgerKeys.account(B::KEY)]),
          sendTransaction: ->(params, _) { warn "SENT \#{params["transaction"]}"; { "status" => "PENDING" } },
          getTransaction: { "status" => "SUCCESS", "resultXdr" => B.result(:tx_success, []) })
        class Orrery::RPC::HTTP; def call(url, body) = NODE.call(url, body); end
      RUBY
      root = File.expand_path("..", __dir__)
      out, err, status = Open3.capture3("ruby", "-I#{root}/lib", "-I#{root}/test", "-r#{folder}/stub.rb", "#{root}/examples/first_payment.rb", *argument,
                                        stdin_data: "#{lines.join("\n")}\n")
      [out, err.scan(/^SENT (\S+)/).flatten.map { |text| Orrery::Transaction.from_base64(text) }, status, err]
    end
  end

  def test_sends_what_was_confirmed
    out, sent, status, err = run_script(SECRET, "", "1.5", "yes", "yes")
    assert status.success?, out + err
    assert_equal %i[payment invoke_host_function], sent.map { |tx| tx.operations.first.body.switch }
    assert_equal 15_000_000, sent.first.operations.first.body.value.amount
    assert sent.all? { |tx| tx.signed_by?(B::KEY) }
    assert_equal 2, out.scan("stellar.expert").length
    refute_includes out + err, SECRET
  end

  def test_sends_nothing_without_a_clear_yes
    [[SECRET, "", "1", "y"], [SECRET, "", "1", ""], [SECRET, "", "6"], [SECRET, "", "0"], [SECRET, "", "1,5"], [SECRET, B::CONTRACT, "1"],
     [SECRET, B::OTHER.address], [B::KEY.address], ["hello"], []].each do |lines|
      out, sent, status, err = run_script(*lines)
      assert_empty sent, lines.inspect
      refute status.success?, lines.inspect
      refute_match(/first_payment\.rb:\d+/, err, "crashed on #{lines.drop(1).inspect}")
      refute_includes out + err, SECRET
    end
  end

  def test_makes_a_new_key
    out, = run_script(argument: "new")
    assert_equal out[/G[A-Z2-7]{55}/], Orrery::KeyPair.from_secret(out[/S[A-Z2-7]{55}/]).address
  end
end
