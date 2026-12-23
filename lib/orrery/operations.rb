# frozen_string_literal: true

module Orrery
  # Every operation a transaction can hold, as methods on the builder. Amounts are
  # text such as "10.5". Accounts are addresses. Assets are "XLM" or "CODE:ISSUER".
  # Any operation also takes source: when a different account performs it.
  module Operations
    AUTHORIZATION = { revoked: 0, authorized: 1, maintain_liabilities: 2 }.freeze
    ACCOUNT_FLAGS = { required: 1, revocable: 2, immutable: 4, clawback_enabled: 8 }.freeze
    # The largest trust limit, which is also the usual one.
    NO_LIMIT = Amount.format(Amount::MAX)

    # Opens a new account, paying its starting balance.
    def create_account(destination:, starting_balance:, source: nil)
      add(:create_account, source, destination: account(destination), starting_balance: Amount.stroops(starting_balance))
    end

    def payment(to:, amount:, asset: "XLM", source: nil)
      add(:payment, source, destination: muxed(to), asset: asset_xdr(asset), amount: positive(amount))
    end

    # Pays an exact amount in one asset while spending at most send_max of another.
    def path_payment_strict_receive(to:, send_asset:, send_max:, dest_asset:, dest_amount:, path: [], source: nil)
      add(:path_payment_strict_receive, source,
          send_asset: asset_xdr(send_asset), send_max: positive(send_max), destination: muxed(to),
          dest_asset: asset_xdr(dest_asset), dest_amount: positive(dest_amount), path: path.map { |a| asset_xdr(a) })
    end

    # Spends an exact amount in one asset, delivering at least dest_min of another.
    def path_payment_strict_send(to:, send_asset:, send_amount:, dest_asset:, dest_min:, path: [], source: nil)
      add(:path_payment_strict_send, source,
          send_asset: asset_xdr(send_asset), send_amount: positive(send_amount), destination: muxed(to),
          dest_asset: asset_xdr(dest_asset), dest_min: positive(dest_min), path: path.map { |a| asset_xdr(a) })
    end

    # Offers to sell. An amount of "0" with an offer_id cancels that offer.
    def manage_sell_offer(selling:, buying:, amount:, price:, offer_id: 0, source: nil)
      add(:manage_sell_offer, source, selling: asset_xdr(selling), buying: asset_xdr(buying),
                                      amount: Amount.stroops(amount), price: Amount.price(price), offer_id: offer_id)
    end

    def manage_buy_offer(selling:, buying:, buy_amount:, price:, offer_id: 0, source: nil)
      add(:manage_buy_offer, source, selling: asset_xdr(selling), buying: asset_xdr(buying),
                                     buy_amount: Amount.stroops(buy_amount), price: Amount.price(price), offer_id: offer_id)
    end

    def create_passive_sell_offer(selling:, buying:, amount:, price:, source: nil)
      add(:create_passive_sell_offer, source, selling: asset_xdr(selling), buying: asset_xdr(buying),
                                              amount: positive(amount), price: Amount.price(price))
    end

    # Changes account settings. Anything left out stays as it is. A signer is
    # { key: "G...", weight: 1 }; a weight of 0 removes it.
    def set_options(home_domain: nil, master_weight: nil, low_threshold: nil, med_threshold: nil, high_threshold: nil,
                    set_flags: nil, clear_flags: nil, inflation_dest: nil, signer: nil, source: nil)
      add(:set_options, source,
          inflation_dest: inflation_dest && account(inflation_dest),
          clear_flags: flags(clear_flags, ACCOUNT_FLAGS), set_flags: flags(set_flags, ACCOUNT_FLAGS),
          master_weight: master_weight, low_threshold: low_threshold, med_threshold: med_threshold,
          high_threshold: high_threshold, home_domain: home_domain,
          signer: signer && XDR::Signer.new(key: signer_key(signer.fetch(:key)), weight: signer.fetch(:weight)))
    end

    # Agrees to hold an asset, or stops with a limit of "0". For pool shares pass
    # asset: [first, second].
    def change_trust(asset:, limit: NO_LIMIT, source: nil)
      line = if asset.is_a?(Array)
               XDR::ChangeTrustAsset.new(:asset_type_pool_share, pool_parameters(*asset))
             else
               Asset.parse(asset).to_xdr_object(XDR::ChangeTrustAsset)
             end
      add(:change_trust, source, line: line, limit: Amount.stroops(limit))
    end

    # Closes an account and sends everything it holds to another.
    def account_merge(into:, source: nil)
      push(XDR::OperationBody.new(:account_merge, muxed(into)), source)
    end

    # Stores up to 64 bytes under a name on the account. A value of nil deletes it.
    def manage_data(name:, value:, source: nil)
      add(:manage_data, source, data_name: name, data_value: value&.b)
    end

    def bump_sequence(to:, source: nil)
      add(:bump_sequence, source, bump_to: to)
    end

    # Sets money aside for others to claim. A claimant is an address, or
    # { destination:, predicate: } with a predicate from ClaimPredicates.
    def create_claimable_balance(asset:, amount:, claimants:, source: nil)
      list = claimants.map do |claimant|
        claimant = { destination: claimant } unless claimant.is_a?(Hash)
        XDR::Claimant.new(:claimant_type_v0, XDR::ClaimantV0.new(
                                               destination: account(claimant.fetch(:destination)),
                                               predicate: claimant.fetch(:predicate) { ClaimPredicates.always }
                                             ))
      end
      add(:create_claimable_balance, source, asset: asset_xdr(asset), amount: positive(amount), claimants: list)
    end

    def claim_claimable_balance(balance_id:, source: nil)
      add(:claim_claimable_balance, source, balance_id: balance(balance_id))
    end

    # Pays another account's reserves until end_sponsoring in the same transaction.
    def begin_sponsoring(account:, source: nil)
      add(:begin_sponsoring_future_reserves, source, sponsored_id: account(account))
    end

    def end_sponsoring(source: nil)
      push(XDR::OperationBody.new(:end_sponsoring_future_reserves), source)
    end

    # Stops sponsoring one thing. Pass a ledger_key from LedgerKeys, or
    # account: and signer: for one signer.
    def revoke_sponsorship(ledger_key: nil, account: nil, signer: nil, source: nil)
      body = if ledger_key
               XDR::RevokeSponsorshipOp.new(:revoke_sponsorship_ledger_entry, ledger_key)
             else
               XDR::RevokeSponsorshipOp.new(:revoke_sponsorship_signer, XDR::RevokeSponsorshipOpSigner.new(
                                                                          account_id: account(account), signer_key: signer_key(signer)
                                                                        ))
             end
      push(XDR::OperationBody.new(:revoke_sponsorship, body), source)
    end

    def clawback(asset:, from:, amount:, source: nil)
      add(:clawback, source, asset: asset_xdr(asset), from: muxed(from), amount: positive(amount))
    end

    def clawback_claimable_balance(balance_id:, source: nil)
      add(:clawback_claimable_balance, source, balance_id: balance(balance_id))
    end

    # For issuers. Flags are :authorized, :maintain_liabilities and :clawback_enabled.
    def set_trust_line_flags(trustor:, asset:, set: [], clear: [], source: nil)
      known = { authorized: 1, maintain_liabilities: 2, clawback_enabled: 4 }
      add(:set_trust_line_flags, source, trustor: account(trustor), asset: asset_xdr(asset),
                                         clear_flags: flags(clear, known) || 0, set_flags: flags(set, known) || 0)
    end

    def liquidity_pool_deposit(pool:, max_a:, max_b:, min_price:, max_price:, source: nil)
      add(:liquidity_pool_deposit, source,
          liquidity_pool_id: pool_id(pool), max_amount_a: positive(max_a), max_amount_b: positive(max_b),
          min_price: Amount.price(min_price), max_price: Amount.price(max_price))
    end

    def liquidity_pool_withdraw(pool:, shares:, min_a:, min_b:, source: nil)
      add(:liquidity_pool_withdraw, source,
          liquidity_pool_id: pool_id(pool), amount: positive(shares),
          min_amount_a: Amount.stroops(min_a), min_amount_b: Amount.stroops(min_b))
    end

    # Runs a contract function with values that are already encoded. Contract#prepare
    # does this for you, with types checked.
    def invoke_contract(contract:, function:, arguments: [], auth: [], source: nil)
      call = XDR::InvokeContractArgs.new(contract_address: Address.parse(contract).to_sc_address,
                                         function_name: function.to_s, args: arguments)
      host_function(XDR::HostFunction.new(:host_function_type_invoke_contract, call), auth: auth, source: source)
    end

    # Puts contract code on the network. Contracts are then created from its hash.
    def upload_contract(wasm:, source: nil)
      host_function(XDR::HostFunction.new(:host_function_type_upload_contract_wasm, wasm.b), source: source)
    end

    # Creates a contract from uploaded code. Its address is
    # Contract.address_from(deployer, salt).
    def create_contract(deployer:, wasm_hash:, salt:, arguments: [], auth: [], source: nil)
      from = XDR::ContractIDPreimageFromAddress.new(address: Address.parse(deployer).to_sc_address, salt: salt.b)
      args = XDR::CreateContractArgsV2.new(
        contract_id_preimage: XDR::ContractIDPreimage.new(:contract_id_preimage_from_address, from),
        executable: XDR::ContractExecutable.new(:contract_executable_wasm, wasm_hash.b),
        constructor_args: arguments
      )
      host_function(XDR::HostFunction.new(:host_function_type_create_contract_v2, args), auth: auth, source: source)
    end

    # Switches on the built in contract for an asset, so other contracts can use it.
    def create_asset_contract(asset:, source: nil)
      args = XDR::CreateContractArgs.new(
        contract_id_preimage: XDR::ContractIDPreimage.new(:contract_id_preimage_from_asset, asset_xdr(asset)),
        executable: XDR::ContractExecutable.new(:contract_executable_stellar_asset)
      )
      host_function(XDR::HostFunction.new(:host_function_type_create_contract, args), source: source)
    end

    # Keeps contract data alive for longer. Which data comes from soroban_data.
    def extend_footprint_ttl(ledgers:, source: nil)
      add(:extend_footprint_ttl, source, ext: XDR::ExtensionPoint.new(0), extend_to: ledgers)
    end

    # Brings back archived contract data. Which data comes from soroban_data.
    def restore_footprint(source: nil)
      add(:restore_footprint, source, ext: XDR::ExtensionPoint.new(0))
    end

    def host_function(function, auth: [], source: nil)
      add(:invoke_host_function, source, host_function: function, auth: auth)
    end

    # The two assets of a pool in the order the network requires.
    def self.pool_parameters(first, second)
      a, b = [first, second].map { |asset| Asset.parse(asset) }.sort_by do |asset|
        [asset.native? ? 0 : (asset.code.length <= 4 ? 1 : 2), asset.code, asset.issuer.to_s]
      end
      raise InvalidInput, "A pool needs two different assets" if a == b

      XDR::LiquidityPoolParameters.new(:liquidity_pool_constant_product, XDR::LiquidityPoolConstantProductParameters.new(
                                                                           asset_a: a.to_xdr_object, asset_b: b.to_xdr_object, fee: XDR::LIQUIDITY_POOL_FEE_V18
                                                                         ))
    end

    private

    def add(kind, source, **fields)
      type = XDR.resolve(XDR::OperationBody.arm(kind).last)
      push(XDR::OperationBody.new(kind, type.new(**fields)), source)
    end

    def push(body, source)
      operations << XDR::Operation.new(source_account: source && muxed(source), body: body)
      self
    end

    def account(value) = Address.parse(value).to_account_id
    def muxed(value) = Address.parse(value).to_muxed_account
    def asset_xdr(value) = Asset.parse(value).to_xdr_object

    def positive(value)
      Amount.stroops(value).tap { |units| raise InvalidInput, "The amount must be above zero" if units.zero? }
    end

    def flags(names, known)
      return nil if names.nil?

      Array(names).sum { |name| known.fetch(name) { raise InvalidInput, "Unknown flag #{name.inspect}" } }
    end

    def balance(id)
      kind, payload = id.match?(/\A\h{72}\z/) ? [:hex, [id[8..]].pack("H*")] : StrKey.decode(id)
      payload = payload.byteslice(1, 32) if kind == :claimable_balance
      raise InvalidInput, "#{id} is not a claimable balance" unless %i[hex claimable_balance].include?(kind)

      XDR::ClaimableBalanceID.new(:claimable_balance_id_type_v0, payload)
    end

    # A pool is its L address, its 64 character ID, or its two assets.
    def pool_id(pool)
      return Orrery.sha256(pool_parameters(*pool).to_xdr) if pool.is_a?(Array)
      return [pool].pack("H*") if pool.match?(/\A\h{64}\z/)

      parsed = Address.parse(pool)
      raise InvalidInput, "#{pool} is not a pool" unless parsed.kind == :liquidity_pool

      parsed.payload
    end

    def pool_parameters(first, second) = Operations.pool_parameters(first, second)

    def signer_key(text)
      kind, payload = StrKey.decode(text)
      case kind
      when :account then XDR::SignerKey.new(:signer_key_type_ed25519, payload)
      when :pre_auth_tx then XDR::SignerKey.new(:signer_key_type_pre_auth_tx, payload)
      when :hash_x then XDR::SignerKey.new(:signer_key_type_hash_x, payload)
      when :signed_payload
        length = payload.byteslice(32, 4).unpack1("L>")
        XDR::SignerKey.new(:signer_key_type_ed25519_signed_payload, XDR::SignerKeyEd25519SignedPayload.new(
                                                                      ed25519: payload.byteslice(0, 32), payload: payload.byteslice(36, length)
                                                                    ))
      else raise InvalidInput, "A signer is a G, T, X or P address"
      end
    end
  end

  # When a claimable balance may be claimed.
  module ClaimPredicates
    class << self
      def always = XDR::ClaimPredicate.new(:claim_predicate_unconditional)
      def before(time) = XDR::ClaimPredicate.new(:claim_predicate_before_absolute_time, time.to_i)
      def within(seconds) = XDR::ClaimPredicate.new(:claim_predicate_before_relative_time, seconds)
      def not(predicate) = XDR::ClaimPredicate.new(:claim_predicate_not, predicate)
      def both(first, second) = XDR::ClaimPredicate.new(:claim_predicate_and, [first, second])
      def either(first, second) = XDR::ClaimPredicate.new(:claim_predicate_or, [first, second])
    end
  end

  # Names for single records on the ledger.
  module LedgerKeys
    class << self
      def account(address)
        XDR::LedgerKey.new(:account, XDR::LedgerKeyAccount.new(account_id: Address.parse(address).to_account_id))
      end

      def trustline(address, asset)
        XDR::LedgerKey.new(:trustline, XDR::LedgerKeyTrustLine.new(
                                         account_id: Address.parse(address).to_account_id,
                                         asset: Asset.parse(asset).to_xdr_object(XDR::TrustLineAsset)
                                       ))
      end

      def data(address, name)
        XDR::LedgerKey.new(:data, XDR::LedgerKeyData.new(account_id: Address.parse(address).to_account_id, data_name: name))
      end

      def offer(address, offer_id)
        XDR::LedgerKey.new(:offer, XDR::LedgerKeyOffer.new(seller_id: Address.parse(address).to_account_id, offer_id: offer_id))
      end

      def claimable_balance(id)
        key = XDR::ClaimableBalanceID.new(:claimable_balance_id_type_v0, Address.parse(id).payload.byteslice(1, 32))
        XDR::LedgerKey.new(:claimable_balance, XDR::LedgerKeyClaimableBalance.new(balance_id: key))
      end

      def contract_data(contract, key, durability = :persistent)
        XDR::LedgerKey.new(:contract_data, XDR::LedgerKeyContractData.new(
                                             contract: Address.parse(contract).to_sc_address, key: key, durability: durability
                                           ))
      end

      def contract_instance(contract)
        contract_data(contract, XDR::SCVal.new(:scv_ledger_key_contract_instance))
      end

      def contract_code(wasm_hash)
        XDR::LedgerKey.new(:contract_code, XDR::LedgerKeyContractCode.new(hash_: wasm_hash))
      end
    end
  end
end
