# frozen_string_literal: true

# Turns the official definition files in xdr/ into lib/orrery/xdr/generated.rb.
# Run it with: rake xdr

class XDRGenerator
  FILES = %w[types contract contract-env-meta contract-meta contract-spec contract-config-setting
             ledger-entries SCP transaction ledger].freeze
  PRIMITIVES = { "int" => "INT", "unsigned int" => "UINT", "hyper" => "HYPER",
                 "unsigned hyper" => "UHYPER", "bool" => "Bool" }.freeze
  # Names every Ruby object already answers to. The field gets a trailing underscore.
  TAKEN = %w[hash method methods send class object_id display freeze dup clone extend tap then].freeze

  def initialize(folder)
    @folder = folder
    @constants = {}
    @enum_values = {}
    @enums = {}
    @out = []
  end

  def run
    FILES.each do |file|
      source = File.read(File.join(@folder, "Stellar-#{file}.x"), encoding: "UTF-8")
      source = source.gsub(%r{/\*.*?\*/}m, "").gsub(%r{//[^\n]*}, "").gsub(/^%.*$/, "")
      @tokens = source.scan(/0x\h+|-?\d+|[A-Za-z_]\w*|[{}()\[\]<>;,=:*]/)
      @file = "Stellar-#{file}.x"
      @out << "" << "    # #{@file}"
      definition until @tokens.empty?
    end
    @out.join("\n")
  end

  private

  def peek = @tokens.first
  def take = @tokens.shift

  def expect(token)
    found = take
    raise "#{@file}: expected #{token}, found #{found} before #{@tokens.first(6).join(" ")}" unless found == token
  end

  def definition
    case (word = take)
    when "namespace" then take && expect("{")
    when "}" then nil
    when "const" then constant
    when "enum" then name = take
                     enum(name)
                     expect(";")
    when "struct" then name = take
                       struct(name)
                       expect(";")
    when "union" then name = take
                      union(name)
                      expect(";")
    when "typedef" then typedef
    else raise "#{@file}: unexpected #{word}"
    end
  end

  def constant
    name = take
    expect("=")
    @constants[name] = Integer(take)
    expect(";")
    @out << "    #{name} = #{@constants[name]}"
  end

  def typedef
    name, type = declaration("")
    expect(";")
    @out << "    #{class_name(name)} = #{type}"
  end

  def enum(name)
    expect("{")
    members = {}
    until peek == "}"
      key = take
      expect("=")
      raw = take
      members[key] = raw.match?(/\A-?(0x)?\h+\z/) ? Integer(raw) : @enum_values.fetch(raw)
      @enum_values[key] = members[key]
      take if peek == ","
    end
    expect("}")
    ruby = class_name(name)
    @enums[ruby] = members.keys
    list = members.map { |key, value| "#{label(key)}: #{value}" }.join(", ")
    @out << "    class #{ruby} < Enum; define({ #{list} }); end"
  end

  def struct(name)
    ruby = class_name(name)
    expect("{")
    fields = []
    until peek == "}"
      fields << declaration(ruby)
      expect(";")
    end
    expect("}")
    list = fields.map { |field, type| "#{field_name(field)}: #{type}" }.join(", ")
    @out << "    class #{ruby} < Struct; define({ #{list} }); end"
  end

  def union(name)
    ruby = class_name(name)
    expect("switch")
    expect("(")
    _switch, switch_type = declaration(ruby)
    expect(")")
    expect("{")
    arms = []
    until peek == "}"
      cases = []
      while %w[case default].include?(peek)
        cases << (take == "default" ? nil : take)
        expect(":")
      end
      if peek == "void"
        take
        arm = [nil, "Void"]
      else
        arm = declaration(ruby)
      end
      expect(";")
      cases.each { |key| arms << [key, arm] }
    end
    expect("}")
    list = arms.map do |key, (field, type)|
      switch = if key.nil? then "nil" elsif key.match?(/\A-?\d/) then key else ":#{label(key)}" end
      "#{switch} => [#{field ? ":#{field_name(field)}" : "nil"}, #{type}]"
    end.join(", ")
    @out << "    class #{ruby} < Union; define(#{switch_type}, { #{list} }); end"
  end

  # Reads "type name" with any brackets, returning the name and a Ruby type.
  def declaration(parent)
    base = type_name(parent)
    if peek == "*"
      take
      return finish_inline([take, "Optional.new(#{base})"], parent)
    end
    name = take
    if peek == "["
      take
      size = take
      expect("]")
      type = base == "opaque" ? "FixedBytes.new(#{size})" : "FixedArray.new(#{base}, #{size})"
    elsif peek == "<"
      take
      limit = peek == ">" ? "nil" : take
      expect(">")
      type = case base
             when "opaque" then "VariableBytes.new(#{limit})"
             when "string" then "VariableBytes.new(#{limit}, text: true)"
             else "VariableArray.new(#{base}, #{limit})"
             end
    else
      type = base
    end
    finish_inline([name, type], parent)
  end

  # An unnamed struct or union takes the name of its parent and field.
  def finish_inline(pair, parent)
    return pair unless @inline

    kind, tokens = @inline
    @inline = nil
    full = "#{parent}#{class_name(pair.first)}"
    outer = @tokens
    @tokens = tokens
    kind == "struct" ? struct(full) : union(full)
    @tokens = outer
    [pair.first, pair.last.sub("INLINE", ":#{full}")]
  end

  def type_name(_parent)
    word = take
    word = "unsigned #{take}" if word == "unsigned"
    if %w[struct union].include?(word) && (peek == "{" || peek == "switch")
      @inline = [word, balanced(word)]
      return "INLINE"
    end
    PRIMITIVES[word] || (%w[opaque string].include?(word) ? word : ":#{class_name(word)}")
  end

  def balanced(_word)
    depth = 0
    taken = []
    loop do
      token = take
      taken << token
      depth += 1 if token == "{"
      depth -= 1 if token == "}"
      return taken if token == "}" && depth.zero?
    end
  end

  def class_name(name)
    name = name.split("_").map { |part| part[0].upcase + part[1..] }.join if name.include?("_")
    name[0].upcase + name[1..]
  end

  # Such as txBAD_SEQ to tx_bad_seq.
  def label(name) = name.gsub(/([a-z])([A-Z])/, '\1_\2').downcase

  def field_name(name)
    snake = name.gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2').gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
    TAKEN.include?(snake) ? "#{snake}_" : snake
  end
end

if $PROGRAM_NAME == __FILE__
  root = File.expand_path("..", __dir__)
  body = XDRGenerator.new(File.join(root, "xdr")).run
  File.write(File.join(root, "lib/orrery/xdr/generated.rb"), <<~RUBY)
    # frozen_string_literal: true

    # Generated by tools/generate_xdr.rb from the files in xdr/. Do not edit.
    # Source: github.com/stellar/stellar-xdr, Copyright Stellar Development Foundation, Apache 2.0.

    module Orrery
      module XDR
    #{body}
      end
    end
  RUBY
  puts "Wrote #{body.scan(/^    class /).length} types"
end
