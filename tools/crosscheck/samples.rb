# frozen_string_literal: true

# Makes random but valid values of every data type, for check.mjs and check.py
# to read with other SDKs. Usage: ruby samples.rb > samples.json
$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "json"
require "orrery"

X = Orrery::XDR

class Sampler
  def initialize(seed) = @random = Random.new(seed)

  def make(type, depth = 0)
    type = X.resolve(type)
    case type
    when X::IntegerType then integer(type.range)
    when X::FixedBytes then @random.bytes(type.instance_variable_get(:@length))
    when X::VariableBytes then text_or_bytes(type)
    when X::FixedArray
      Array.new(type.instance_variable_get(:@length)) { make(type.instance_variable_get(:@element), depth + 1) }
    when X::VariableArray
      count = depth > 5 ? 0 : @random.rand(0..[type.instance_variable_get(:@limit), 2].min)
      Array.new(count) { make(type.instance_variable_get(:@element), depth + 1) }
    when X::Optional
      depth > 5 || @random.rand < 0.4 ? nil : make(type.instance_variable_get(:@element), depth + 1)
    else made_by_name(type, depth)
    end
  end

  private

  def made_by_name(type, depth)
    return @random.rand < 0.5 if type == X::Bool
    return nil if type == X::Void
    return type.members.keys.sample(random: @random) if type < X::Enum
    return type.new(**type.fields.transform_values { |field| make(field, depth + 1) }) if type < X::Struct

    choices = type.arms.keys
    # Deep down, prefer cases that carry nothing so samples stay finite.
    choices = type.arms.min_by(6) { |_, (_, arm)| weight(arm) }.map(&:first) if depth > 6
    key = choices.sample(random: @random)
    key = other_case(type) if key.nil?
    type.new(key, make(type.arm(key).last, depth + 1))
  end

  def weight(arm)
    return 0 if arm == X::Void

    X.resolve(arm).is_a?(Class) ? 2 : 1
  end

  def other_case(type)
    switch = X.resolve(type.instance_variable_get(:@switch_type))
    ((switch.respond_to?(:members) ? switch.members.keys : [0, 1]) - type.arms.keys).sample(random: @random)
  end

  def integer(range)
    edge = @random.rand
    return range.begin if edge < 0.1
    return range.end if edge < 0.2

    @random.rand(range)
  end

  def text_or_bytes(type)
    length = @random.rand(0..[type.instance_variable_get(:@limit), 9].min)
    return @random.bytes(length) unless type.instance_variable_get(:@text)

    Array.new(length) { ("a".."z").to_a.sample(random: @random) }.join
  end
end

sampler = Sampler.new((ENV["SEED"] || 1).to_i)
rounds = (ENV["ROUNDS"] || 8).to_i
samples = X.constants.sort.flat_map do |name|
  type = X.const_get(name)
  next [] unless type.is_a?(Class) && type.superclass != Object && [X::Struct, X::Union, X::Enum].include?(type.superclass)

  Array.new(rounds) do
    value = sampler.make(type)
    text = [type.dump(value)].pack("m0")
    back = type.from_base64(text)
    raise "#{name} did not survive a round trip" unless type.dump(back) == type.dump(value)

    [name, text]
  end
end
puts JSON.generate(samples)
