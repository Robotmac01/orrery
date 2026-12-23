# frozen_string_literal: true

module Orrery
  # A contract on the network. Its functions, argument types and error names come
  # from the contract itself.
  class Contract
    # Failures of the built in contract behind every asset, which has no interface
    # of its own to name them.
    ASSET_ERRORS = {
      1 => ["InternalError", "Something went wrong inside the asset contract."],
      2 => ["OperationNotSupportedError", "This asset does not allow that."],
      3 => ["AlreadyInitializedError", "The asset contract is already switched on."],
      4 => ["UnauthorizedError", "The caller is not allowed to do this."],
      5 => ["AuthenticationError", "A signature was wrong."],
      6 => ["AccountMissingError", "That account does not exist."],
      7 => ["AccountIsNotClassic", "That is not an ordinary account."],
      8 => ["NegativeAmountError", "The amount is below zero."],
      9 => ["AllowanceError", "The spender was not approved for that much, or the approval ran out."],
      10 => ["BalanceError", "The balance is too low, or the receiver's limit would be passed."],
      11 => ["BalanceDeauthorizedError", "The issuer has frozen this balance."],
      12 => ["OverflowError", "The number is too large."],
      13 => ["TrustlineMissingError", "The account has not agreed to hold this asset."]
    }.freeze

    # An account that never exists. Reading a contract needs a sender but no signature.
    NOBODY = StrKey.encode(:account, "\0" * 32)

    attr_reader :client, :address

    class << self
      def address_for(preimage, network = Network::MAINNET)
        full = XDR::HashIDPreimage.new(:envelope_type_contract_id, XDR::HashIDPreimageContractID.new(
                                                                     network_id: network.id, contract_id_preimage: preimage
                                                                   ))
        StrKey.encode(:contract, Orrery.sha256(full.to_xdr))
      end

      # The address create_contract will give a new contract.
      def address_from(deployer, salt, network = Network::MAINNET)
        from = XDR::ContractIDPreimageFromAddress.new(address: Address.parse(deployer).to_sc_address, salt: salt.b)
        address_for(XDR::ContractIDPreimage.new(:contract_id_preimage_from_address, from), network)
      end
    end

    # @param spec [Spec, nil] only needed for contracts that do not publish one
    def initialize(client, address, spec: nil)
      @client = client
      @address = Address.parse(address)
      raise InvalidInput, "#{address} is not a contract address" unless @address.contract?

      @spec = spec
    end

    def spec
      @spec ||= case executable.switch
                when :contract_executable_stellar_asset then Spec.asset_contract
                when :contract_executable_wasm then Spec.from_wasm(wasm)
                else raise Error, "This contract keeps its code elsewhere. Pass its interface with spec:"
                end
    end

    # @return [Array<Spec::Function>] print one to see how to call it
    def functions = spec.functions.values

    def asset_contract? = executable.switch == :contract_executable_stellar_asset

    # The contract's code, or nil for built in asset contracts.
    def wasm
      return nil unless executable.switch == :contract_executable_wasm

      @wasm ||= begin
        entry = client.rpc.ledger_entries(LedgerKeys.contract_code(executable.wasm_hash)).values.first
        raise NotFound, "The code for #{address} is archived or missing" unless entry

        entry.contract_code.code
      end
    end

    # Asks a contract something. Nothing is sent, signed or paid.
    #
    #   token.read(:balance, id: "G...")
    #
    # A function that would change something raises, so a read can never be
    # mistaken for a payment that went through.
    def read(function, **arguments)
      call = prepare(function, arguments, source: NOBODY)
      if call.changes_something?
        raise Error, "#{function} changes data, so reading it would do nothing. Use prepare and submit."
      end

      call.result
    end

    # Checks a call against the live network and returns it unsent, with its
    # result and cost.
    #
    #   call = token.prepare(:transfer, { from: a, to: b, amount: 5 }, source: a)
    #   call.submit(key)
    def prepare(function, arguments = {}, source:, fee: nil, memo: nil)
      raise InvalidInput, "Contract calls cannot carry a memo. Use an M address instead." if memo

      values = spec.encode_arguments(function, arguments)
      Call.new(self, function.to_sym, values, source: Address.parse(source), fee: fee).simulate
    end

    # What this contract announced recently.
    def events(**options) = client.events(contract: address, **options)

    # Builds the right error for a refused call, naming it when possible.
    def failure(message, diagnostics)
      match = message.match(/Error\((\w+), #?(\w+)\)/)
      kind, code = match&.captures
      return ContractError.new("#{address} refused the call: #{message.lines.first&.strip}", details: message) unless kind == "Contract"

      number = code.to_i
      origin = origin_of(number, diagnostics)
      named = origin.named_error(number)
      text = named ? "#{named.name}#{": #{named.doc.strip}" unless named.doc.to_s.strip.empty?}" : "error number #{number}, which its author did not name"
      ContractError.new("#{origin.address} refused the call with #{text}",
                        code: number, name: named&.name&.to_sym, explanation: named&.doc, details: message)
    end

    def named_error(number)
      return spec.errors[number] unless asset_contract?

      name, doc = ASSET_ERRORS[number]
      name && Spec::NamedError.new(number, name, doc)
    rescue Error
      nil
    end

    def inspect = "#<Orrery::Contract #{address}>"

    private

    def executable
      @executable ||= begin
        entry = client.rpc.ledger_entries(LedgerKeys.contract_instance(address)).values.first
        raise NotFound, "There is no contract at #{address} on #{client.network.name}" unless entry

        entry.contract_data.val.instance.executable
      end
    end

    # The error number belongs to whichever contract raised it first, which may be
    # one that this contract called.
    def origin_of(number, diagnostics)
      diagnostics.each do |text|
        event = XDR::DiagnosticEvent.from_base64(text).event
        topics = event.body.value.topics
        next unless event.contract_id && topics.length > 1 && topics[0].switch == :scv_symbol && topics[0].sym.to_s == "error"
        next unless topics[1].switch == :scv_error && topics[1].error.switch == :sce_contract && topics[1].error.value == number

        found = StrKey.encode(:contract, event.contract_id)
        return found == address ? self : client.contract(found)
      end
      self
    rescue XDR::Error
      self
    end
  end

  # One contract call that has been checked but not sent.
  class Call
    # Roughly how long a permission from another account stays good: 100 ledgers is
    # a little over eight minutes.
    PERMISSION_LEDGERS = 100

    attr_reader :contract, :function, :source, :auth

    def initialize(contract, function, values, source:, fee:)
      @contract = contract
      @function = function
      @values = values
      @source = source
      @fee = fee || TransactionBuilder::MINIMUM_FEE
      @chosen_fee = fee
      @auth = []
    end

    # Runs the call against current network state.
    def simulate(auth_mode: nil)
      answer = client.rpc.simulate(draft, auth_mode: auth_mode)
      raise contract.failure(answer["error"], answer["events"] || []) if answer["error"]

      @simulation = answer
      outcome = answer.fetch("results").first
      @returned = XDR::SCVal.from_base64(outcome["xdr"])
      @data = XDR::SorobanTransactionData.from_base64(answer.fetch("transactionData"))
      # In enforce mode the signatures are ours, so they are kept.
      @auth = (outcome["auth"] || []).map { |text| XDR::SorobanAuthorizationEntry.from_base64(text) } unless auth_mode == "enforce"
      self
    end

    # What the function would return right now.
    def result = contract.spec.decode_result(function, @returned)

    # What the network charges for the work, in stroops, before the inclusion fee.
    def resource_fee = @simulation["minResourceFee"].to_i

    def changes_something?
      auth.any? || @data.resources.footprint.read_write.any?
    end

    # Everyone other than the sender who still has to agree.
    # @return [Array<Address>]
    def waiting_for
      auth.reject { |entry| Auth.signed?(entry) }.filter_map { |entry| Auth.signer(entry) }.uniq
    end

    # Signs the permissions that belong to this key.
    def authorize(key)
      mine = auth.select { |entry| !Auth.signed?(entry) && Auth.signer(entry).base == key.address }
      raise InvalidInput, "#{key.address} has nothing to approve here" if mine.empty?

      expires = client.rpc.latest_ledger.fetch("sequence") + PERMISSION_LEDGERS
      @auth = auth.map { |entry| mine.include?(entry) ? Auth.sign(entry, key, network: client.network, expires: expires) : entry }
      self
    end

    # The finished transaction, unsigned. Hand it to a wallet, or call submit.
    def transaction
      raise Error, "Still waiting for approval from #{waiting_for.join(", ")}" if waiting_for.any?

      # Checking signatures costs a little more than the first estimate assumed.
      simulate(auth_mode: "enforce") if auth.any? { |entry| Auth.signer(entry) }
      client.transaction(source, fee: @chosen_fee, soroban_data: @data) { |tx| add_call(tx, auth) }
    end

    # Signs, sends and waits for the outcome.
    # @return [Receipt]
    def submit(*keys)
      raise InvalidInput, "Pass the key pair for #{source}" if keys.empty?

      client.submit(transaction.sign(*keys))
    end

    def inspect = "#<Orrery::Call #{function} on #{contract.address}>"

    private

    def client = contract.client

    def draft
      builder = TransactionBuilder.new(source: source, sequence: 0, network: client.network, fee: @fee)
      add_call(builder, auth)
      builder.build
    end

    def add_call(builder, entries)
      builder.invoke_contract(contract: contract.address, function: function, arguments: @values, auth: entries)
    end
  end
end
