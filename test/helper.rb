# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "orrery"

# Stands in for a node. Each method answers from a script, so tests can stage
# failures that are hard to cause on a real network. Nothing here reaches users.
class ScriptedNode
  attr_reader :calls, :log

  def initialize(passphrase: Orrery::Network::MAINNET.passphrase, **answers)
    @answers = { getNetwork: { "passphrase" => passphrase } }.merge(answers)
    @calls = Hash.new(0)
    @log = []
  end

  def call(url, body)
    request = JSON.parse(body)
    name = request["method"].to_sym
    @calls[name] += 1
    @log << [url, name, request["params"]]
    answer = @answers.fetch(name) { raise "No scripted answer for #{name}" }
    answer = answer[[@calls[name] - 1, answer.length - 1].min] if answer.is_a?(Array)
    answer = answer.call(request["params"], url) if answer.respond_to?(:call)
    raise answer if answer.is_a?(Exception)

    JSON.generate(answer.key?("error") && answer.length == 1 ? answer : { "result" => answer })
  end
end

module Build
  X = Orrery::XDR
  V = Orrery::Val
  KEY = Orrery::KeyPair.from_seed("\x01" * 32)
  OTHER = Orrery::KeyPair.from_seed("\x02" * 32)
  CONTRACT = Orrery::StrKey.encode(:contract, "\x09" * 32)
  INNER = Orrery::StrKey.encode(:contract, "\x0a" * 32)

  module_function

  def type(name, value = nil) = X::SCSpecTypeDef.new(:"sc_spec_type_#{name}", value)
  def udt(name) = type(:udt, X::SCSpecTypeUDT.new(name: name))
  def entry(kind, value) = X::SCSpecEntry.new(:"sc_spec_entry_#{kind}_v0", value)

  def function(name, inputs = {}, output = nil)
    entry(:function, X::SCSpecFunctionV0.new(
                       doc: "", name: name, outputs: [output].compact,
                       inputs: inputs.map { |key, kind| X::SCSpecFunctionInputV0.new(doc: "", name: key.to_s, type: kind) }
                     ))
  end

  def struct(name, fields)
    list = fields.map { |key, kind| X::SCSpecUDTStructFieldV0.new(doc: "", name: key.to_s, type: kind) }
    entry(:udt_struct, X::SCSpecUDTStructV0.new(doc: "", lib: "", name: name, fields: list))
  end

  def choice(name, cases)
    list = cases.map do |key, types|
      if types.empty?
        X::SCSpecUDTUnionCaseV0.new(:sc_spec_udt_union_case_void_v0, X::SCSpecUDTUnionCaseVoidV0.new(doc: "", name: key.to_s))
      else
        X::SCSpecUDTUnionCaseV0.new(:sc_spec_udt_union_case_tuple_v0,
                                    X::SCSpecUDTUnionCaseTupleV0.new(doc: "", name: key.to_s, type: types))
      end
    end
    entry(:udt_union, X::SCSpecUDTUnionV0.new(doc: "", lib: "", name: name, cases: list))
  end

  def enum(name, cases)
    list = cases.map { |key, value| X::SCSpecUDTEnumCaseV0.new(doc: "", name: key.to_s, value: value) }
    entry(:udt_enum, X::SCSpecUDTEnumV0.new(doc: "", lib: "", name: name, cases: list))
  end

  def errors(name, cases)
    list = cases.map { |key, (value, doc)| X::SCSpecUDTErrorEnumCaseV0.new(doc: doc.to_s, name: key.to_s, value: value) }
    entry(:udt_error_enum, X::SCSpecUDTErrorEnumV0.new(doc: "", lib: "", name: name, cases: list))
  end

  # The smallest Wasm file that carries an interface.
  def wasm(entries)
    body = entries.map(&:to_xdr).join.b
    name = "contractspecv0"
    section = leb(name.bytesize) + name.b + body
    "\0asm\x01\0\0\0".b + "\0".b + leb(section.bytesize) + section
  end

  def leb(number)
    bytes = []
    loop do
      byte = number & 0x7f
      number >>= 7
      bytes << (number.zero? ? byte : byte | 0x80)
      break if number.zero?
    end
    bytes.pack("C*")
  end

  # Answers getLedgerEntries for contracts (address => entries) and accounts.
  def ledger(contracts: {}, accounts: {})
    data = {}
    contracts.each do |address, entries|
      code = wasm(entries)
      hash = Orrery.sha256(code)
      instance = X::SCVal.new(:scv_contract_instance, X::SCContractInstance.new(
                                                        executable: X::ContractExecutable.new(:contract_executable_wasm, hash)
                                                      ))
      key = Orrery::LedgerKeys.contract_instance(address)
      data[key.to_base64] = X::LedgerEntryData.new(:contract_data, X::ContractDataEntry.new(
                                                                     ext: X::ExtensionPoint.new(0), contract: key.contract_data.contract,
                                                                     key: key.contract_data.key, durability: :persistent, val: instance
                                                                   ))
      data[Orrery::LedgerKeys.contract_code(hash).to_base64] = X::LedgerEntryData.new(
        :contract_code, X::ContractCodeEntry.new(ext: X::ContractCodeEntryExt.new(0), hash_: hash, code: code)
      )
    end
    accounts.each do |address, sequence|
      data[Orrery::LedgerKeys.account(address).to_base64] = X::LedgerEntryData.new(:account, X::AccountEntry.new(
                                                                                               account_id: Orrery::Address.parse(address).to_account_id, balance: 105_000_000, seq_num: sequence,
                                                                                               num_sub_entries: 0, flags: 0, home_domain: "", thresholds: "\x01\0\0\0".b, signers: [], ext: X::AccountEntryExt.new(0)
                                                                                             ))
    end
    lambda do |params, _url|
      { "entries" => params["keys"].filter_map { |key| data[key] && { "key" => key, "xdr" => data[key].to_base64 } } }
    end
  end

  def simulation(value, writes: [], auth: [])
    data = X::SorobanTransactionData.new(
      ext: X::SorobanTransactionDataExt.new(0), resource_fee: 5000,
      resources: X::SorobanResources.new(instructions: 1, disk_read_bytes: 1, write_bytes: 1,
                                         footprint: X::LedgerFootprint.new(read_only: [], read_write: writes))
    )
    { "results" => [{ "xdr" => value.to_base64, "auth" => auth.map(&:to_base64) }],
      "transactionData" => data.to_base64, "minResourceFee" => "5000" }
  end

  def result(code, value = nil)
    X::TransactionResult.new(fee_charged: 100, ext: X::TransactionResultExt.new(0),
                             result: X::TransactionResultResult.new(code, value)).to_base64
  end
end
