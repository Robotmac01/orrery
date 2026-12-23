# frozen_string_literal: true

module Orrery
  # Every error this library raises descends from Orrery::Error.
  class Error < StandardError; end

  # An address, key, amount or asset that is not written correctly.
  class InvalidInput < Error; end

  # No node could be reached, or none gave a usable answer.
  class NetworkError < Error; end

  # A node understood the request and refused it.
  class RPCError < Error
    attr_reader :code, :data

    def initialize(message, code: nil, data: nil)
      @code = code
      @data = data
      super(message)
    end
  end

  # An account, contract or ledger entry that does not exist.
  class NotFound < Error; end

  # A contract refused a call.
  #
  # `code` is the number the contract returned. `name` and `explanation` come from
  # the contract's own published interface when its author included them.
  class ContractError < Error
    attr_reader :code, :name, :explanation, :details

    def initialize(message, code: nil, name: nil, explanation: nil, details: nil)
      @code = code
      @name = name
      @explanation = explanation
      @details = details
      super(message)
    end
  end

  # The receiver says it cannot tell whose money this is without a memo, and the
  # transaction has none (SEP-29). Exchanges often do this. Nothing was sent.
  class MemoRequired < Error
    attr_reader :address

    def initialize(address)
      @address = address
      super("#{address} needs a memo to know who the money is for, and this transaction has none. " \
            "Ask the receiver for it. Nothing was sent.")
    end
  end

  # The network received a transaction and turned it down, or it ran and failed.
  class TransactionFailed < Error
    attr_reader :transaction_hash, :result

    def initialize(message, hash: nil, result: nil)
      @transaction_hash = hash
      @result = result
      super(message)
    end
  end

  # The transaction was sent but its outcome is not known yet. It may still
  # succeed, so look it up by hash before sending anything again.
  class OutcomeUnknown < Error
    attr_reader :transaction_hash

    def initialize(message, transaction_hash:)
      @transaction_hash = transaction_hash
      super(message)
    end
  end
end
