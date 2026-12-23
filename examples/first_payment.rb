# frozen_string_literal: true

# Sends one small real payment on Stellar mainnet, then, if you agree, moves a
# little XLM through its smart contract. Run it on your own computer.
#
#   gem install orrery
#   ruby first_payment.rb new    makes a new account key
#   ruby first_payment.rb        sends the payment
#
# Your secret key is typed here, is not shown, is not saved and is not sent anywhere.

require "io/console"
require "orrery"

LIMIT = "5"

def ask(question)
  print "#{question} "
  answer = $stdin.gets or abort("\nStopped. Nothing was sent.")
  answer.strip
end

def confirm(question)
  ask("#{question} Type yes to go ahead:").downcase == "yes"
end

def ask_secret
  print "Secret key (starts with S, stays hidden as you type): "
  text = $stdin.tty? ? $stdin.noecho(&:gets) : $stdin.gets
  puts
  Orrery::KeyPair.from_secret(text.to_s.strip)
end

def show(receipt)
  puts "Done. Fee charged: #{Orrery::Amount.format(receipt.fee)} XLM"
  puts "See it: https://stellar.expert/explorer/public/tx/#{receipt.id}"
end

if ARGV.first == "new"
  key = Orrery::KeyPair.random
  puts "Address, safe to share:      #{key.address}"
  puts "Secret key, never share it:  #{key.secret}"
  puts
  puts "Write the secret key down somewhere safe. It cannot be recovered."
  puts "Then send 3 XLM or more to the address to open the account."
  exit
end

begin
  stellar = Orrery::Client.new
  key = ask_secret
  puts "Your address: #{key.address}"
  puts "Balance: #{stellar.balance(key.address)} XLM"
  puts

  to = ask("Send to which address? Press Enter to send to yourself, which costs only the fee.")
  to = key.address if to.empty?
  receiver = Orrery::Address.parse(to)
  abort "That is not an account address. Nothing was sent." unless %i[account muxed_account].include?(receiver.kind)
  stellar.account(receiver)

  memo = ""
  unless receiver.base == key.address
    puts "If this address belongs to an exchange, it needs the memo the exchange gave you."
    puts "Without it the money can be lost."
    memo = ask("Memo, or press Enter for none:")
  end
  # Exchanges expect a number memo when they give you a number.
  memo = memo.empty? ? nil : (memo.match?(/\A\d+\z/) ? Integer(memo, 10) : memo)

  amount = ask("How much XLM? At most #{LIMIT}:")
  units = Orrery::Amount.stroops(amount)
  abort "Keep this first test between 0 and #{LIMIT} XLM. Nothing was sent." unless units.between?(1, Orrery::Amount.stroops(LIMIT))

  tx = stellar.transaction(key.address, memo: memo) { |t| t.payment(to: receiver, amount: amount) }
  puts
  puts "Amount:  #{Orrery::Amount.format(units)} XLM"
  puts "To:      #{receiver}#{" (yourself)" if receiver.base == key.address}"
  puts "Memo:    #{memo || "none"}"
  puts "Fee:     at most #{Orrery::Amount.format(tx.fee)} XLM"
  abort "Stopped. Nothing was sent." unless confirm("This sends real money and cannot be undone.")

  show(stellar.submit(tx.sign(key)))
  puts

  call = stellar.asset_contract("XLM").prepare(:transfer, { from: key.address, to: key.address, amount: 1 }, source: key.address)
  puts "Second test: move 0.0000001 XLM to yourself through the XLM smart contract."
  puts "Fee: about #{Orrery::Amount.format(call.resource_fee)} XLM"
  if confirm("This proves contract calls work too.")
    show(call.submit(key))
  else
    puts "Skipped. The payment above still counts."
  end
rescue Orrery::OutcomeUnknown => e
  puts e.message
  puts "Check before running this again: https://stellar.expert/explorer/public/tx/#{e.transaction_hash}"
  exit 1
rescue Orrery::NotFound => e
  puts e.message
  puts "An account opens when it first receives at least 1 XLM. Nothing was sent by this step."
  exit 1
rescue Orrery::Error => e
  puts e.message
  exit 1
end
