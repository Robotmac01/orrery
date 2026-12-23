# frozen_string_literal: true

module Orrery
  class RPC
    # The page's own address passes the request to a mainnet node.
    class HTTP
      def call(_url, body)
        JS.global.orreryRpc(body).await.to_s
      rescue JS::Error
        raise NetworkError, "could not be reached"
      end
    end
  end
end

$stdout = $stderr = OrreryScreen.new

module OrreryPage
  def self.run(code)
    eval(code, TOPLEVEL_BINDING.dup, "your code", 1)
    true
  rescue Exception => e # rubocop:disable Lint/RescueException
    line = e.is_a?(SyntaxError) ? nil : e.backtrace.to_a.filter_map { |entry| entry[/\Ayour code:(\d+)/, 1] }.first
    $stdout.puts "#{e.class}#{" on line #{line}" if line}\n#{e.message}"
    false
  end
end
