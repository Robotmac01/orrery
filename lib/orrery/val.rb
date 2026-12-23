# frozen_string_literal: true

module Orrery
  # Contract values, to and from plain Ruby.
  #
  # Reading never needs help. Writing whole numbers does, because a contract
  # tells u32 from i128 and Ruby does not. Spec looks the right type up for you;
  # use Val.i128(5) and friends only when building a value by hand.
  module Val
    # An error value returned by a contract, rather than raised by one.
    ErrorValue = ::Struct.new(:type, :code)

    WIDE = { u128: [128, false], i128: [128, true], u256: [256, false], i256: [256, true] }.freeze
    NARROW = %i[u32 i32 u64 i64 timepoint duration].freeze

    class << self
      NARROW.each do |type|
        define_method(type) { |number| XDR::SCVal.new(:"scv_#{type}", whole(number, type)) }
      end

      WIDE.each do |type, (bits, signed)|
        define_method(type) { |number| wide(type, bits, signed, number) }
      end

      def bool(value)
        raise InvalidInput, "#{value.inspect} is not true or false" unless [true, false].include?(value)

        XDR::SCVal.new(:scv_bool, value)
      end

      def void = XDR::SCVal.new(:scv_void)
      def bytes(value) = XDR::SCVal.new(:scv_bytes, String(value).b)
      def string(value) = XDR::SCVal.new(:scv_string, String(value))

      def symbol(value)
        text = value.to_s
        raise InvalidInput, "#{text.inspect} is not a contract symbol" unless text.match?(/\A[A-Za-z0-9_]{0,32}\z/)

        XDR::SCVal.new(:scv_symbol, text)
      end

      def address(value) = XDR::SCVal.new(:scv_address, Address.parse(value).to_sc_address)
      def vec(values) = XDR::SCVal.new(:scv_vec, values)

      # Contracts require map keys in one fixed order, so they are sorted here.
      # @param pairs [Array<Array(XDR::SCVal, XDR::SCVal)>]
      def map(pairs)
        sorted = pairs.sort { |a, b| compare(a.first, b.first) }
        sorted.each_cons(2) do |a, b|
          raise InvalidInput, "The same key appears twice in a map" if compare(a.first, b.first).zero?
        end
        XDR::SCVal.new(:scv_map, sorted.map { |key, value| XDR::SCMapEntry.new(key: key, val: value) })
      end

      # Ruby to contract value, for everything whose type is obvious.
      def from(value)
        case value
        when XDR::SCVal then value
        when nil then void
        when true, false then bool(value)
        when Symbol then symbol(value)
        when Address, KeyPair then address(value)
        when String then value.encoding == Encoding::BINARY ? bytes(value) : string(value)
        when Array then vec(value.map { |item| from(item) })
        when Hash then map(value.map { |key, item| [from(key), from(item)] })
        when Integer
          raise InvalidInput, "Say which kind of number #{value} is, for example Orrery::Val.i128(#{value})"
        else raise InvalidInput, "#{value.inspect} has no contract equivalent"
        end
      end

      # Contract value to Ruby.
      def to_ruby(val)
        case val.switch
        when :scv_void, :scv_ledger_key_contract_instance then nil
        when :scv_u128, :scv_i128 then (val.value.hi << 64) + val.value.lo
        when :scv_u256, :scv_i256
          parts = val.value
          (parts.hi_hi << 192) + (parts.hi_lo << 128) + (parts.lo_hi << 64) + parts.lo_lo
        when :scv_symbol then val.value.to_sym
        when :scv_address then Address.from_xdr(val.value)
        when :scv_vec then (val.value || []).map { |item| to_ruby(item) }
        when :scv_map then (val.value || []).to_h { |entry| [to_ruby(entry.key), to_ruby(entry.val)] }
        when :scv_error then ErrorValue.new(val.value.switch, val.value.value)
        else val.value
        end
      end

      # The order the network itself uses for contract values.
      def compare(left, right)
        kinds = [left, right].map { |val| XDR::SCValType.number(val.switch) }
        return kinds[0] <=> kinds[1] unless kinds[0] == kinds[1]

        case left.switch
        when :scv_vec then compare_lists(left.value || [], right.value || [])
        when :scv_map
          compare_lists(*[left, right].map { |val| (val.value || []).flat_map { |entry| [entry.key, entry.val] } })
        when :scv_address then left.value.to_xdr <=> right.value.to_xdr
        when :scv_bool then (left.value ? 1 : 0) <=> (right.value ? 1 : 0)
        when :scv_symbol, :scv_string, :scv_bytes then left.value.to_s.b <=> right.value.to_s.b
        when :scv_void then 0
        else
          a = to_ruby(left)
          b = to_ruby(right)
          a.is_a?(Integer) ? a <=> b : left.to_xdr <=> right.to_xdr
        end
      end

      private

      def compare_lists(left, right)
        left.zip(right).each do |a, b|
          return 1 if b.nil?

          order = compare(a, b)
          return order unless order.zero?
        end
        left.length <=> right.length
      end

      def whole(number, type)
        raise InvalidInput, "#{number.inspect} is not a whole number (#{type})" unless number.is_a?(Integer)

        range = XDR.resolve(XDR::SCVal.arm(:"scv_#{type}").last).range
        raise InvalidInput, "#{number} does not fit in #{type}" unless range.cover?(number)

        number
      end

      def wide(type, bits, signed, number)
        raise InvalidInput, "#{number.inspect} is not a whole number (#{type})" unless number.is_a?(Integer)

        range = signed ? -(2**(bits - 1))..(2**(bits - 1) - 1) : 0..(2**bits - 1)
        raise InvalidInput, "#{number} does not fit in #{type}" unless range.cover?(number)

        mask = 2**64 - 1
        names = bits == 128 ? %i[hi lo] : %i[hi_hi hi_lo lo_hi lo_lo]
        parts = names.each_with_index.to_h do |name, index|
          part = number >> (64 * (names.length - 1 - index))
          # Only the first part keeps the sign.
          [name, index.zero? && signed ? part : part & mask]
        end
        layout = { u128: XDR::UInt128Parts, i128: XDR::Int128Parts,
                   u256: XDR::UInt256Parts, i256: XDR::Int256Parts }.fetch(type)
        XDR::SCVal.new(:"scv_#{type}", layout.new(**parts))
      end
    end
  end
end
