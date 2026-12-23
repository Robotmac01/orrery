# frozen_string_literal: true

require "rake/testtask"

Rake::TestTask.new(:test) do |task|
  task.libs = %w[lib test]
  task.pattern = "test/*_test.rb"
  task.warning = true
end

desc "Read real contracts and transactions from Stellar mainnet"
Rake::TestTask.new(:live) do |task|
  task.libs = %w[lib test]
  task.pattern = "test/live/*_test.rb"
end

desc "Compare every type, transaction, signature and sign in with the official JavaScript SDK"
task :crosscheck do
  Dir.chdir("tools/crosscheck") do
    sh "npm install --no-audit --no-fund --silent" unless File.exist?("node_modules")
    sh "ROUNDS=40 ruby samples.rb > samples.json && node check_types.mjs samples.json"
    sh "ruby transactions.rb > transactions.json && node check_transactions.mjs transactions.json"
    sh "ruby sign_in.rb make > sign_in.json && node check_sign_in.mjs sign_in.json theirs.json && ruby sign_in.rb read theirs.json"
    sh "ruby payment_links.rb make > links.json && node check_payment_links.mjs links.json their_links.json && ruby payment_links.rb read their_links.json"
  end
end

desc "Rebuild the data types from the official definition files"
task(:xdr) { ruby "tools/generate_xdr.rb" }

task default: :test
