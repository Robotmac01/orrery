# frozen_string_literal: true

require_relative "helper"

class SpecTest < Minitest::Test
  include Orrery
  B = Build

  def setup
    @spec = Spec.from_wasm(B.wasm([
                                    B.struct("Point", { y: B.type(:i32), x: B.type(:i32) }),
                                    B.struct("Pair", { "0" => B.type(:u32), "1" => B.type(:string) }),
                                    B.choice("Shape", { Empty: [], Circle: [B.udt("Point"), B.type(:u64)] }),
                                    B.enum("Color", { Red: 1, Blue: 7 }),
                                    B.errors("Oops", { TooBig: [3, "The number is above the limit."] }),
                                    B.function("draw", { shape: B.udt("Shape"), color: B.udt("Color"),
                                                         note: B.type(:option, XDR::SCSpecTypeOption.new(value_type: B.type(:string))) }, B.udt("Shape")),
                                    B.function("id", { tag: B.type(:bytes_n, XDR::SCSpecTypeBytesN.new(n: 4)) })
                                  ]))
  end

  def test_describes_functions
    assert_equal "draw(shape: Shape, color: Color, note: option<string>) -> Shape", @spec.function(:draw).to_s
    assert_equal ["TooBig", "The number is above the limit."], @spec.errors[3].to_a.last(2)
  end

  def test_custom_types_survive_a_round_trip
    { "Point" => { x: -1, y: 2 }, "Pair" => [5, "five"], "Shape" => [:Circle, { x: 0, y: 9 }, 2**64 - 1],
      "Color" => :Blue }.each do |name, value|
      assert_equal value, @spec.decode(@spec.encode(value, B.udt(name)), B.udt(name)), name
    end
    assert_equal :Empty, @spec.decode(@spec.encode(:Empty, B.udt("Shape")), B.udt("Shape"))
  end

  def test_struct_fields_are_sent_in_network_order
    sent = @spec.encode({ y: 2, x: 1 }, B.udt("Point"))
    assert_equal %w[x y], sent.value.map { |entry| entry.key.sym }
  end

  def test_optional_arguments_can_be_left_out
    values = @spec.encode_arguments(:draw, { shape: :Empty, color: 1 })
    assert_equal :scv_void, values.last.switch
  end

  def test_mistakes_are_explained
    {
      "no function paint" => -> { @spec.encode_arguments(:paint, {}) },
      "needs color" => -> { @spec.encode_arguments(:draw, { shape: :Empty }) },
      "does not take size" => -> { @spec.encode_arguments(:draw, { shape: :Empty, color: 1, size: 2 }) },
      "Use one of Red, Blue" => -> { @spec.encode_arguments(:draw, { shape: :Empty, color: :Green }) },
      "Use one of Empty, Circle" => -> { @spec.encode_arguments(:draw, { shape: :Square, color: 1 }) },
      "Expected 4 bytes, got 3" => -> { @spec.encode_arguments(:id, { tag: "abc" }) },
      "does not fit in i32" => -> { @spec.encode({ x: 2**40, y: 0 }, B.udt("Point")) },
      "needs y" => -> { @spec.encode({ x: 1 }, B.udt("Point")) }
    }.each { |text, action| assert_includes assert_raises(InvalidInput, text, &action).message, text }
  end

  def test_damaged_code_is_refused
    code = B.wasm([B.function("a")])
    assert_raises(Error) { Spec.from_wasm("not wasm") }
    assert_raises(Error) { Spec.from_wasm(code[0..-5]) }
    assert_raises(Error) { Spec.from_wasm(code[0, 8]) }
    assert_raises(Error) { Spec.from_wasm("#{code[0, 9]}#{"\xff" * 9}".b) }
  end
end
