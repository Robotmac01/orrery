# frozen_string_literal: true

# What the browser version needs in place of Ruby's own json and net/http. Loaded
# before the SDK, which is then used unchanged.
require "js"
require "digest"
require "digest/sha2.so"
begin
  require "strscan"
rescue LoadError
  # The scanner itself is built in. Only an optional helper file is missing here.
  raise unless defined?(StringScanner)
end

module JSON
  class ParserError < StandardError; end

  ESCAPES = { "\"" => "\\\"", "\\" => "\\\\", "\n" => "\\n", "\r" => "\\r", "\t" => "\\t" }.freeze
  PLAIN = { "n" => "\n", "r" => "\r", "t" => "\t", "b" => "\b", "f" => "\f" }.freeze

  class << self
    def generate(value)
      case value
      when nil then "null"
      when true, false, Integer, Float then value.to_s
      when Array then "[#{value.map { |item| generate(item) }.join(",")}]"
      when Hash then "{#{value.map { |key, item| "#{generate(key.to_s)}:#{generate(item)}" }.join(",")}}"
      else "\"#{value.to_s.gsub(/["\\\x00-\x1f]/) { |char| ESCAPES[char] || format("\\u%04x", char.ord) }}\""
      end
    end

    def parse(text)
      input = StringScanner.new(text)
      value = read(input)
      raise ParserError, "unexpected text" unless input.eos?

      value
    end

    private

    def read(input)
      input.skip(/\s+/)
      value = if input.skip(/\{/) then read_object(input)
              elsif input.skip(/\[/) then read_array(input)
              elsif input.scan(/"((?:[^"\\]|\\.)*)"/m) then unescape(input[1])
              elsif (number = input.scan(/-?\d+(\.\d+)?([eE][+-]?\d+)?/)) then input[1] || input[2] ? number.to_f : number.to_i
              elsif input.skip(/true/) then true
              elsif input.skip(/false/) then false
              elsif input.skip(/null/) then nil
              else raise ParserError, "unexpected text"
              end
      input.skip(/\s+/)
      value
    end

    def read_object(input)
      result = {}
      return result if input.skip(/\s*\}/)

      loop do
        key = read(input)
        input.skip(/:/) or raise ParserError, "expected a colon"
        result[key] = read(input)
        return result if input.skip(/\}/)

        input.skip(/,/) or raise ParserError, "expected a comma"
      end
    end

    def read_array(input)
      result = []
      return result if input.skip(/\s*\]/)

      loop do
        result << read(input)
        return result if input.skip(/\]/)

        input.skip(/,/) or raise ParserError, "expected a comma"
      end
    end

    def unescape(text)
      return text unless text.include?("\\")

      text.gsub(/\\(u\h{4}|.)/m) do
        code = Regexp.last_match(1)
        code.length == 5 ? [code[1..].hex].pack("U") : PLAIN.fetch(code, code)
      end
    end
  end
end

# Sends whatever Ruby prints to the page.
class OrreryScreen
  def write(*parts) = parts.sum { |part| JS.global.orreryWrite(part.to_s) && part.to_s.bytesize }
  def flush = self
  def sync = true
  def sync=(value); end
  def tty? = false
  def print(*items) = items.each { |item| write(item) } && nil

  def puts(*items)
    return write("\n") if items.empty?

    items.flatten.each { |item| write(item.to_s.end_with?("\n") ? item.to_s : "#{item}\n") }
    nil
  end
end
