# frozen_string_literal: true

# Sign in (SEP-10), compared both ways with the official JavaScript SDK.
#   ruby sign_in.rb make          challenges made here, for the SDK to check
#   ruby sign_in.rb read FILE     challenges the SDK made, checked here
$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "orrery"
include Orrery

SERVER = KeyPair.from_seed("\x01" * 32)
VISITOR = KeyPair.from_seed("\x02" * 32)
NOBODY = Object.new
def NOBODY.account(_) = raise(NotFound, "no account")

def server
  WebAuth::Server.new(key: SERVER, home_domain: "example.com", web_auth_domain: "auth.example.com", token_secret: "s" * 32, client: NOBODY)
end

if ARGV.first == "make"
  accounts = [[VISITOR.address, nil], [VISITOR.address, 0], [VISITOR.address, 2**64 - 1], [Address.muxed(VISITOR, 9).to_s, nil]]
  puts JSON.generate(accounts.map do |account, memo|
    text = server.challenge(account, memo: memo)["transaction"]
    { account: account, memo: memo&.to_s, signed: Transaction.from_base64(text).sign(VISITOR).to_base64 }
  end)
else
  cases = JSON.parse(File.read(ARGV[1]))
  cases.each do |item|
    result = begin
      server.verify(server.token(item["transaction"])).subject
    rescue WebAuth::Rejected => e
      e
    end
    right = item["good"] ? result == item["subject"] : result.is_a?(WebAuth::Rejected)
    abort "#{item["name"]}: got #{result.inspect}" unless right
  end
  good = cases.count { |item| item["good"] }
  puts "#{good} sign ins made by the JavaScript SDK accepted, #{cases.length - good} altered ones refused by both"
end
