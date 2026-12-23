# frozen_string_literal: true

module Orrery
  # Stellar's binary data format. The types themselves are generated from the
  # official definition files into generated.rb. This file holds the rules for
  # reading and writing them.
  module XDR
    # Raised when bytes cannot be read as the type asked for, or a value does
    # not fit the type it is being written as.
    class Error < Orrery::Error; end

    # Nested values deeper than this are refused, so hostile input cannot
    # exhaust the stack.
    MAX_DEPTH = 200

    # Reads primitives from a binary string and never past its end.
    class Reader
      attr_reader :position
      attr_accessor :depth

      def initialize(bytes)
        @bytes = bytes.b
        @position = 0
        @depth = 0
      end

      def take(count)
        raise Error, "Ran out of data: needed #{count} bytes, #{remaining} left" if count > remaining

        slice = @bytes.byteslice(@position, count)
        @position += count
        slice
      end

      def remaining
        @bytes.bytesize - @position
      end

      def padded(length)
        value = take(length)
        padding = take(-length % 4)
        raise Error, "Padding bytes must be zero" unless padding.delete("\0").empty?

        value
      end

      def nested
        @depth += 1
        raise Error, "Nested more than #{MAX_DEPTH} levels deep" if @depth > MAX_DEPTH

        result = yield
        @depth -= 1
        result
      end
    end

    # A fixed size whole number.
    class IntegerType
      attr_reader :range

      def initialize(name, format, range)
        @name = name
        @format = format
        @range = range
        @size = [0].pack(format).bytesize
      end

      def read(reader)
        reader.take(@size).unpack1(@format)
      end

      def write(value, out)
        raise Error, "#{value.inspect} is not a whole number for #{@name}" unless value.is_a?(Integer)
        raise Error, "#{value} is out of range for #{@name}" unless @range.cover?(value)

        out << [value].pack(@format)
      end
    end

    INT = IntegerType.new("int", "l>", -(2**31)..(2**31 - 1))
    UINT = IntegerType.new("unsigned int", "L>", 0..(2**32 - 1))
    HYPER = IntegerType.new("hyper", "q>", -(2**63)..(2**63 - 1))
    UHYPER = IntegerType.new("unsigned hyper", "Q>", 0..(2**64 - 1))

    # true or false.
    module Bool
      def self.read(reader)
        case (value = UINT.read(reader))
        when 0 then false
        when 1 then true
        else raise Error, "#{value} is not a boolean"
        end
      end

      def self.write(value, out)
        raise Error, "#{value.inspect} is not true or false" unless [true, false].include?(value)

        UINT.write(value ? 1 : 0, out)
      end
    end

    # No data at all.
    module Void
      def self.read(_reader) = nil

      def self.write(value, _out)
        raise Error, "This case carries no value, got #{value.inspect}" unless value.nil?
      end
    end

    # Bytes of an exact length.
    class FixedBytes
      def initialize(length)
        @length = length
      end

      def read(reader) = reader.padded(@length)

      def write(value, out)
        unless value.is_a?(String) && value.bytesize == @length
          raise Error, "Expected exactly #{@length} bytes, got #{value.is_a?(String) ? value.bytesize : value.inspect}"
        end

        out << value.b << ("\0" * (-@length % 4))
      end
    end

    # Bytes or text up to a maximum length.
    class VariableBytes
      def initialize(limit, text: false)
        @limit = limit || (2**32 - 1)
        @text = text
      end

      def read(reader)
        length = UINT.read(reader)
        raise Error, "Length #{length} is over the limit of #{@limit}" if length > @limit

        value = reader.padded(length)
        return value unless @text

        text = value.dup.force_encoding(Encoding::UTF_8)
        text.valid_encoding? ? text : value
      end

      def write(value, out)
        value = value.to_s if @text && value.is_a?(Symbol)
        raise Error, "Expected a String, got #{value.inspect}" unless value.is_a?(String)
        raise Error, "#{value.bytesize} bytes is over the limit of #{@limit}" if value.bytesize > @limit

        UINT.write(value.bytesize, out)
        out << value.b << ("\0" * (-value.bytesize % 4))
      end
    end

    # A list of an exact length.
    class FixedArray
      def initialize(element, length)
        @element = element
        @length = length
      end

      def read(reader)
        type = XDR.resolve(@element)
        reader.nested { Array.new(@length) { type.read(reader) } }
      end

      def write(value, out)
        unless value.is_a?(Array) && value.length == @length
          raise Error, "Expected a list of exactly #{@length} items"
        end

        type = XDR.resolve(@element)
        value.each { |item| type.write(item, out) }
      end
    end

    # A list of up to a maximum length.
    class VariableArray
      def initialize(element, limit)
        @element = element
        @limit = limit || (2**32 - 1)
      end

      def read(reader)
        length = UINT.read(reader)
        raise Error, "Length #{length} is over the limit of #{@limit}" if length > @limit
        # Every item takes at least four bytes, so a false length is caught
        # before any memory is set aside for it.
        raise Error, "List claims #{length} items but only #{reader.remaining} bytes are left" if length > reader.remaining / 4

        type = XDR.resolve(@element)
        reader.nested { Array.new(length) { type.read(reader) } }
      end

      def write(value, out)
        raise Error, "Expected a list, got #{value.inspect}" unless value.is_a?(Array)
        raise Error, "#{value.length} items is over the limit of #{@limit}" if value.length > @limit

        UINT.write(value.length, out)
        type = XDR.resolve(@element)
        value.each { |item| type.write(item, out) }
      end
    end

    # A value that may be missing.
    class Optional
      def initialize(element)
        @element = element
      end

      def read(reader)
        reader.nested { Bool.read(reader) ? XDR.resolve(@element).read(reader) : nil }
      end

      def write(value, out)
        Bool.write(!value.nil?, out)
        XDR.resolve(@element).write(value, out) unless value.nil?
      end
    end

    # Reading and writing whole values, shared by every generated type.
    module Conversions
      # @param bytes [String] raw bytes holding exactly one value
      def from_xdr(bytes)
        reader = Reader.new(bytes)
        value = read(reader)
        raise Error, "#{reader.remaining} bytes left over after #{self}" unless reader.remaining.zero?

        value
      end

      # @param text [String] the base64 form used by Stellar's APIs
      def from_base64(text)
        from_xdr(text.unpack1("m0"))
      rescue ArgumentError
        raise Error, "That is not valid base64"
      end

      # Reads values one after another until the data ends.
      def stream(bytes)
        reader = Reader.new(bytes)
        values = []
        values << read(reader) while reader.remaining.positive?
        values
      end

      def dump(value)
        out = String.new(encoding: Encoding::BINARY)
        write(value, out)
        out
      end
    end

    # Instance side of Conversions.
    module Instance
      def to_xdr = self.class.dump(self)

      def to_base64 = [to_xdr].pack("m0")

      def ==(other)
        other.class == self.class && other.to_xdr == to_xdr
      end
      alias eql? ==

      def hash = to_xdr.hash
    end

    # A named set of numbers. In Ruby each one is a symbol.
    class Enum
      class << self
        include Conversions
        attr_reader :members

        def define(members)
          @members = members.freeze
          @names = members.invert.freeze
        end

        def read(reader)
          number = INT.read(reader)
          @names.fetch(number) { raise Error, "#{number} is not a known #{self}" }
        end

        def write(value, out)
          INT.write(number(value), out)
        end

        def number(value)
          @members.fetch(value) { raise Error, "#{value.inspect} is not a known #{self}" }
        end
      end
    end

    # A record with named fields.
    class Struct
      include Instance

      class << self
        include Conversions
        attr_reader :fields

        def define(fields)
          @fields = fields.freeze
          fields.each_key { |name| attr_reader name }
        end

        def read(reader)
          reader.nested do
            values = @fields.transform_values { |type| XDR.resolve(type).read(reader) }
            new(**values)
          end
        end

        def write(value, out)
          raise Error, "Expected #{self}, got #{value.class}" unless value.is_a?(self)

          @fields.each do |name, type|
            XDR.resolve(type).write(value.public_send(name), out)
          rescue Error => e
            raise e if e.message.start_with?(self.to_s)

            raise Error, "#{self}.#{name}: #{e.message}"
          end
        end
      end

      def initialize(**values)
        fields = self.class.fields
        unknown = values.keys - fields.keys
        raise Error, "#{self.class} has no field #{unknown.first}" if unknown.any?

        missing = fields.keys - values.keys
        # A missing optional field is simply absent.
        missing.reject! { |name| fields[name].is_a?(Optional) }
        raise Error, "#{self.class} needs #{missing.join(", ")}" if missing.any?

        fields.each_key { |name| instance_variable_set(:"@#{name}", values[name]) }
      end

      # A copy with some fields replaced.
      def with(**changes)
        self.class.new(**self.class.fields.keys.to_h { |name| [name, public_send(name)] }, **changes)
      end

      def to_h
        self.class.fields.keys.to_h { |name| [name, XDR.plain(public_send(name))] }
      end
    end

    # One of several cases, chosen by a switch value.
    class Union
      include Instance
      attr_reader :switch, :value

      class << self
        include Conversions

        # arms maps each case to [name, type]. A nil key holds the default.
        def define(switch_type, arms)
          @switch_type = switch_type
          @arms = arms.freeze
          arms.each_value do |name, _type|
            next if name.nil? || method_defined?(name)

            define_method(name) do
              arm = self.class.arm(switch).first
              raise Error, "#{self.class} holds #{switch.inspect}, not #{name}" unless arm == name

              value
            end
          end
        end

        def arms = @arms

        def arm(switch)
          @arms.fetch(switch) { @arms.fetch(nil) { raise Error, "#{self} has no case #{switch.inspect}" } }
        end

        def read(reader)
          reader.nested do
            switch = XDR.resolve(@switch_type).read(reader)
            new(switch, XDR.resolve(arm(switch).last).read(reader))
          end
        end

        def write(value, out)
          raise Error, "Expected #{self}, got #{value.class}" unless value.is_a?(self)

          XDR.resolve(@switch_type).write(value.switch, out)
          XDR.resolve(arm(value.switch).last).write(value.value, out)
        end
      end

      def initialize(switch, value = nil)
        self.class.arm(switch)
        @switch = switch
        @value = value
      end

      def to_h
        { switch => XDR.plain(value) }
      end
    end

    class << self
      # Types name each other before they exist, so a reference is a symbol
      # until the first time it is used.
      def resolve(type)
        return type unless type.is_a?(Symbol)

        (@resolved ||= {})[type] ||= begin
          target = const_get(type)
          target.is_a?(Symbol) ? resolve(target) : target
        end
      end

      # Plain hashes, arrays and strings, for printing and logging.
      def plain(value)
        case value
        when Struct, Union then value.to_h
        when Array then value.map { |item| plain(item) }
        when String then value.encoding == Encoding::BINARY ? value.unpack1("H*") : value
        else value
        end
      end
    end
  end
end
