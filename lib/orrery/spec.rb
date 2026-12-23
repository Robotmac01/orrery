# frozen_string_literal: true

module Orrery
  # A contract's published interface: its functions, types, errors and events.
  #
  # Contracts carry this inside their own code, so nothing has to be generated or
  # kept in step by hand. Spec reads it and converts values both ways.
  class Spec
    # One callable function.
    Function = ::Struct.new(:name, :inputs, :output, :doc) do
      # Such as "transfer(from: address, to: address, amount: i128)".
      def to_s
        args = inputs.map { |name, type| "#{name}: #{Spec.type_name(type)}" }.join(", ")
        "#{name}(#{args})#{" -> #{Spec.type_name(output)}" if output}"
      end
    end

    # One numbered failure the contract's author defined.
    NamedError = ::Struct.new(:code, :name, :doc)

    SIMPLE = %i[bool u32 i32 u64 i64 timepoint duration u128 i128 u256 i256 string symbol address].freeze

    attr_reader :entries

    class << self
      def from_wasm(wasm)
        section = custom_section(wasm, "contractspecv0")
        raise Error, "This contract does not publish its interface" unless section

        new(XDR::SCSpecEntry.stream(section))
      end

      def asset_contract
        @asset_contract ||= new(XDR::SCSpecEntry.stream(ASSET_CONTRACT.unpack1("m")))
      end

      # A type as its author would write it.
      def type_name(type)
        case type.switch
        when :sc_spec_type_option then "option<#{type_name(type.option.value_type)}>"
        when :sc_spec_type_result
          "result<#{type_name(type.result.ok_type)}, #{type_name(type.result.error_type)}>"
        when :sc_spec_type_vec then "vec<#{type_name(type.vec.element_type)}>"
        when :sc_spec_type_map then "map<#{type_name(type.map.key_type)}, #{type_name(type.map.value_type)}>"
        when :sc_spec_type_tuple then "(#{type.tuple.value_types.map { |item| type_name(item) }.join(", ")})"
        when :sc_spec_type_bytes_n then "bytes<#{type.bytes_n.n}>"
        when :sc_spec_type_udt then type.udt.name
        else type.switch.to_s.delete_prefix("sc_spec_type_")
        end
      end

      # Joins every custom section with the given name. A Wasm file is a list of
      # sections, each a number, a length and its bytes.
      def custom_section(wasm, wanted)
        raise Error, "That is not Wasm code" unless wasm.b.start_with?("\0asm".b)

        position = 8
        found = nil
        while position < wasm.bytesize
          id = wasm.getbyte(position)
          size, position = leb128(wasm, position + 1)
          finish = position + size
          raise Error, "The Wasm code is cut short" if finish > wasm.bytesize

          if id.zero?
            length, start = leb128(wasm, position)
            if wasm.byteslice(start, length) == wanted
              found = (found || "".b) + wasm.byteslice(start + length...finish).b
            end
          end
          position = finish
        end
        found
      end

      private

      def leb128(bytes, position)
        value = 0
        5.times do |index|
          byte = bytes.getbyte(position) or raise Error, "The Wasm code is cut short"
          position += 1
          value |= (byte & 0x7f) << (7 * index)
          return [value, position] if byte < 0x80
        end
        raise Error, "The Wasm code is damaged"
      end
    end

    def initialize(entries)
      @entries = entries
      @types = {}
      entries.each do |entry|
        next if %i[sc_spec_entry_function_v0 sc_spec_entry_event_v0].include?(entry.switch)

        @types[entry.value.name] = entry
      end
    end

    # @return [Hash{Symbol => Function}]
    def functions
      @functions ||= entries.select { |entry| entry.switch == :sc_spec_entry_function_v0 }.to_h do |entry|
        fn = entry.function_v0
        inputs = fn.inputs.to_h { |input| [input.name.to_sym, input.type] }
        [fn.name.to_sym, Function.new(fn.name.to_sym, inputs, fn.outputs.first, fn.doc)]
      end
    end

    # @return [Hash{Integer => NamedError}]
    def errors
      @errors ||= entries.select { |entry| entry.switch == :sc_spec_entry_udt_error_enum_v0 }
                         .flat_map { |entry| entry.value.cases }
                         .each_with_object({}) do |item, found|
        # Two lists can reuse a number. The first one listed is kept, as in the official SDKs.
        found[item.value] ||= NamedError.new(item.value, item.name, item.doc)
      end
    end

    def function(name)
      functions.fetch(name.to_sym) do
        raise InvalidInput, "This contract has no function #{name}. It has: #{functions.keys.join(", ")}"
      end
    end

    # Turns named Ruby arguments into the ordered list the contract expects.
    def encode_arguments(name, arguments)
      fn = function(name)
      arguments = arguments.transform_keys(&:to_sym)
      extra = arguments.keys - fn.inputs.keys
      raise InvalidInput, "#{name} does not take #{extra.join(", ")}. It is #{fn}" if extra.any?

      fn.inputs.map do |input, type|
        unless arguments.key?(input) || type.switch == :sc_spec_type_option
          raise InvalidInput, "#{name} needs #{input}. It is #{fn}"
        end

        encode(arguments[input], type)
      rescue InvalidInput => e
        raise e if e.message.include?(fn.to_s)

        raise InvalidInput, "#{name}, argument #{input}: #{e.message}"
      end
    end

    def decode_result(name, val)
      output = function(name).output
      output ? decode(val, output) : Val.to_ruby(val)
    end

    # Ruby value to contract value of a given type.
    def encode(value, type)
      return value if value.is_a?(XDR::SCVal)

      kind = type.switch.to_s.delete_prefix("sc_spec_type_").to_sym
      return Val.public_send(kind, value) if SIMPLE.include?(kind)

      case kind
      when :val then Val.from(value)
      when :void then value.nil? ? Val.void : raise(InvalidInput, "Expected nothing, got #{value.inspect}")
      when :muxed_address then Val.address(value)
      when :bytes then Val.bytes(text(value))
      when :bytes_n
        bytes = text(value)
        size = type.bytes_n.n
        raise InvalidInput, "Expected #{size} bytes, got #{bytes.bytesize}" unless bytes.bytesize == size

        Val.bytes(bytes)
      when :option then value.nil? ? Val.void : encode(value, type.option.value_type)
      when :result then encode(value, type.result.ok_type)
      when :vec then Val.vec(list(value).map { |item| encode(item, type.vec.element_type) })
      when :map
        raise InvalidInput, "Expected a Hash, got #{value.inspect}" unless value.is_a?(Hash)

        Val.map(value.map { |key, item| [encode(key, type.map.key_type), encode(item, type.map.value_type)] })
      when :tuple then encode_tuple(value, type.tuple.value_types)
      when :udt then encode_custom(value, type.udt.name)
      else raise InvalidInput, "Values of type #{kind} cannot be sent"
      end
    end

    # Contract value of a given type to Ruby.
    def decode(val, type)
      case type.switch
      when :sc_spec_type_option then val.switch == :scv_void ? nil : decode(val, type.option.value_type)
      when :sc_spec_type_result
        val.switch == :scv_error ? Val.to_ruby(val) : decode(val, type.result.ok_type)
      when :sc_spec_type_vec then items(val).map { |item| decode(item, type.vec.element_type) }
      when :sc_spec_type_map
        (val.map || []).to_h { |e| [decode(e.key, type.map.key_type), decode(e.val, type.map.value_type)] }
      when :sc_spec_type_tuple then items(val).zip(type.tuple.value_types).map { |item, kind| decode(item, kind) }
      when :sc_spec_type_udt then decode_custom(val, type.udt.name)
      else Val.to_ruby(val)
      end
    end

    private

    def items(val) = val.vec || []

    def text(value)
      return value if value.is_a?(String)

      raise InvalidInput, "Expected a String of bytes, got #{value.inspect}"
    end

    def list(value)
      return value if value.is_a?(Array)

      raise InvalidInput, "Expected a list, got #{value.inspect}"
    end

    def encode_tuple(value, types)
      raise InvalidInput, "Expected #{types.length} items" unless list(value).length == types.length

      Val.vec(value.zip(types).map { |item, type| encode(item, type) })
    end

    def custom_type(name)
      @types.fetch(name) { raise Error, "The contract mentions a type #{name} but does not describe it" }
    end

    def encode_custom(value, name)
      entry = custom_type(name)
      case entry.switch
      when :sc_spec_entry_udt_struct_v0 then encode_struct(value, entry.value)
      when :sc_spec_entry_udt_union_v0 then encode_choice(value, entry.value)
      else
        choice = entry.value.cases.find { |item| item.value == value || item.name == value.to_s }
        unless choice
          raise InvalidInput, "#{value.inspect} is not a #{name}. Use one of #{entry.value.cases.map(&:name).join(", ")}"
        end

        Val.u32(choice.value)
      end
    end

    # A struct whose fields are numbered is really a tuple.
    def tuple_struct?(struct)
      struct.fields.any? && struct.fields.all? { |field| field.name.match?(/\A\d+\z/) }
    end

    def encode_struct(value, struct)
      return encode_tuple(value, struct.fields.map(&:type)) if tuple_struct?(struct)
      raise InvalidInput, "#{struct.name} is written as a Hash, got #{value.inspect}" unless value.is_a?(Hash)

      given = value.transform_keys(&:to_s)
      extra = given.keys - struct.fields.map(&:name)
      raise InvalidInput, "#{struct.name} has no field #{extra.join(", ")}" if extra.any?

      Val.map(struct.fields.map do |field|
        unless given.key?(field.name) || field.type.switch == :sc_spec_type_option
          raise InvalidInput, "#{struct.name} needs #{field.name}"
        end

        [Val.symbol(field.name), encode(given[field.name], field.type)]
      end)
    end

    # A choice is :Name, or [:Name, value, ...] when it carries values.
    def encode_choice(value, union)
      name, *values = value
      choice = union.cases.map(&:value).find { |item| item.name == name.to_s }
      unless choice
        raise InvalidInput, "#{name.inspect} is not a #{union.name}. Use one of #{union.cases.map { |c| c.value.name }.join(", ")}"
      end

      types = choice.is_a?(XDR::SCSpecUDTUnionCaseTupleV0) ? choice.type : []
      raise InvalidInput, "#{name} carries #{types.length} values, got #{values.length}" if types.length != values.length

      Val.vec([Val.symbol(name)] + values.zip(types).map { |item, type| encode(item, type) })
    end

    def decode_custom(val, name)
      entry = custom_type(name)
      case entry.switch
      when :sc_spec_entry_udt_struct_v0 then decode_struct(val, entry.value)
      when :sc_spec_entry_udt_union_v0
        tag, *values = items(val)
        choice = entry.value.cases.map(&:value).find { |item| item.name == tag.sym.to_s }
        return Val.to_ruby(val) unless choice
        return choice.name.to_sym unless choice.is_a?(XDR::SCSpecUDTUnionCaseTupleV0)

        [choice.name.to_sym, *values.zip(choice.type).map { |item, type| decode(item, type) }]
      else
        number = Val.to_ruby(val)
        entry.value.cases.find { |item| item.value == number }&.name&.to_sym || number
      end
    end

    def decode_struct(val, struct)
      return items(val).zip(struct.fields).map { |item, field| decode(item, field.type) } if tuple_struct?(struct)

      types = struct.fields.to_h { |field| [field.name, field.type] }
      (val.map || []).to_h do |entry|
        name = entry.key.sym.to_s
        [name.to_sym, types[name] ? decode(entry.val, types[name]) : Val.to_ruby(entry.val)]
      end
    end
  end
end
