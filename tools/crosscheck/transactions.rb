# frozen_string_literal: true

# Builds one transaction for each operation, plus signatures, permissions and
# contract arguments. check_transactions.mjs builds the same ones with the
# official JavaScript SDK. Usage: ruby transactions.rb > transactions.json
$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "json"
require "orrery"

include Orrery

KEY = KeyPair.from_seed("\x01" * 32)
OTHER = KeyPair.from_seed("\x02" * 32)
ISSUER = KeyPair.from_seed("\x03" * 32)
A = KEY.address
B = OTHER.address
USD = "USD:#{ISSUER.address}"
LONG = "LONGERCODE:#{ISSUER.address}"
MUXED = Address.muxed(B, 1234).to_s
BALANCE = StrKey.encode(:claimable_balance, "\0#{"\x07" * 32}")
POOL = "ab" * 32

def tx(**options, &)
  TransactionBuilder.new(source: A, sequence: 41, valid_for: nil, **options).tap(&).build.sign(KEY)
end

operations = {
  create_account: ->(t) { t.create_account(destination: B, starting_balance: "10") },
  payment: ->(t) { t.payment(to: B, amount: "10.5") },
  payment_muxed_asset: ->(t) { t.payment(to: MUXED, amount: "0.0000001", asset: USD, source: B) },
  strict_receive: ->(t) { t.path_payment_strict_receive(to: B, send_asset: "XLM", send_max: "5", dest_asset: USD, dest_amount: "1", path: [LONG]) },
  strict_send: ->(t) { t.path_payment_strict_send(to: B, send_asset: "XLM", send_amount: "5", dest_asset: USD, dest_min: "1", path: [LONG]) },
  sell_offer: ->(t) { t.manage_sell_offer(selling: "XLM", buying: USD, amount: "100", price: "0.1234567", offer_id: 7) },
  buy_offer: ->(t) { t.manage_buy_offer(selling: "XLM", buying: USD, buy_amount: "100", price: "3") },
  passive_offer: ->(t) { t.create_passive_sell_offer(selling: USD, buying: "XLM", amount: "1", price: "1.5") },
  set_options: lambda { |t|
    t.set_options(home_domain: "example.com", master_weight: 2, low_threshold: 1, med_threshold: 2, high_threshold: 3,
                  set_flags: %i[required revocable], clear_flags: [:clawback_enabled], signer: { key: B, weight: 1 })
  },
  change_trust: ->(t) { t.change_trust(asset: USD) },
  change_trust_pool: ->(t) { t.change_trust(asset: [USD, "XLM"], limit: "50") },
  merge: ->(t) { t.account_merge(into: B) },
  data: ->(t) { t.manage_data(name: "note", value: "hello") },
  data_delete: ->(t) { t.manage_data(name: "note", value: nil) },
  bump: ->(t) { t.bump_sequence(to: 99) },
  claimable: lambda { |t|
    t.create_claimable_balance(asset: USD, amount: "3", claimants: [
                                 B, { destination: A, predicate: ClaimPredicates.not(ClaimPredicates.either(ClaimPredicates.before(1_900_000_000), ClaimPredicates.within(60))) }
                               ])
  },
  claim: ->(t) { t.claim_claimable_balance(balance_id: BALANCE) },
  sponsor: ->(t) { t.begin_sponsoring(account: B).end_sponsoring(source: B) },
  revoke_account: ->(t) { t.revoke_sponsorship(ledger_key: LedgerKeys.account(B)) },
  revoke_signer: ->(t) { t.revoke_sponsorship(account: B, signer: A) },
  clawback: ->(t) { t.clawback(asset: USD, from: B, amount: "2") },
  clawback_balance: ->(t) { t.clawback_claimable_balance(balance_id: BALANCE) },
  trust_flags: ->(t) { t.set_trust_line_flags(trustor: B, asset: USD, set: [:authorized], clear: [:clawback_enabled]) },
  pool_deposit: ->(t) { t.liquidity_pool_deposit(pool: POOL, max_a: "1", max_b: "2", min_price: "0.5", max_price: "2") },
  pool_withdraw: ->(t) { t.liquidity_pool_withdraw(pool: POOL, shares: "1", min_a: "0.1", min_b: "0.2") },
  upload: ->(t) { t.upload_contract(wasm: "\0asm\x01\0\0\0") },
  create: ->(t) { t.create_contract(deployer: A, wasm_hash: "\x05" * 32, salt: "\x06" * 32, arguments: [Val.u32(9)]) },
  asset_contract: ->(t) { t.create_asset_contract(asset: USD) },
  extend: ->(t) { t.extend_footprint_ttl(ledgers: 1000) },
  restore: ->(t) { t.restore_footprint }
}

built = operations.transform_values { |block| tx(&block) }
built[:memo_text] = tx(memo: "thanks", valid_after: 5, valid_until: 1_900_000_000) { |t| t.payment(to: B, amount: "1") }
built[:memo_id] = tx(memo: 2**64 - 1, fee: 250) { |t| t.payment(to: B, amount: "1").payment(to: A, amount: "2", source: B) }
built[:fee_bump] = tx { |t| t.payment(to: B, amount: "1") }.fee_bump(payer: B, fee: 500).sign(OTHER)

spec = Spec.from_wasm(File.binread(File.expand_path("../../test/fixtures/types.wasm", __dir__))) if ENV["WITH_WASM"]

numbers = [0, 1, -1, 2**63, -(2**63), 2**64, 2**127 - 1, -(2**127), 12_345_678_901_234_567_890_123]
values = numbers.map { |n| [["i128", n.to_s], Val.i128(n)] } +
         numbers.reject(&:negative?).map { |n| [["u128", n.to_s], Val.u128(n)] } +
         (numbers + [2**255 - 1, -(2**255)]).map { |n| [["i256", n.to_s], Val.i256(n)] } +
         [0, 2**64, 2**256 - 1].map { |n| [["u256", n.to_s], Val.u256(n)] }

invocation = XDR::SorobanAuthorizedInvocation.new(
  function: XDR::SorobanAuthorizedFunction.new(
    :soroban_authorized_function_type_contract_fn,
    XDR::InvokeContractArgs.new(contract_address: Address.parse(Asset.native.contract_address).to_sc_address,
                                function_name: "transfer", args: [Val.address(A), Val.address(B), Val.i128(5)])
  ), sub_invocations: []
)
permissions = %i[soroban_credentials_address soroban_credentials_address_v2].to_h do |kind|
  empty = XDR::SorobanAuthorizationEntry.new(
    credentials: XDR::SorobanCredentials.new(kind, XDR::SorobanAddressCredentials.new(
                                                     address: Address.parse(B).to_sc_address, nonce: 123_456, signature_expiration_ledger: 0, signature: Val.void
                                                   )), root_invocation: invocation
  )
  [kind, { unsigned: empty.to_base64, signed: Auth.sign(empty, OTHER, network: Network::MAINNET, expires: 777).to_base64 }]
end

puts JSON.generate(
  transactions: built.transform_values { |item| { envelope: item.to_base64, hash: item.id } },
  values: values.map { |(type, number), val| [type, number, val.to_base64] },
  permissions: permissions,
  addresses: { xlm: Asset.native.contract_address, usd: Asset.parse(USD).contract_address,
               deployed: Contract.address_from(A, "\x06" * 32), muxed: MUXED, balance: BALANCE,
               pool: StrKey.encode(:liquidity_pool, Orrery.sha256(Operations.pool_parameters(USD, "XLM").to_xdr)) }
)
