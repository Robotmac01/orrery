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

desc "Compare every type, transaction and signature with the official JavaScript SDK"
task :crosscheck do
  Dir.chdir("tools/crosscheck") do
    sh "npm install --no-audit --no-fund --silent" unless File.exist?("node_modules")
    sh "ROUNDS=40 ruby samples.rb > samples.json && node check_types.mjs samples.json"
    sh "ruby transactions.rb > transactions.json && node check_transactions.mjs transactions.json"
  end
end

desc "Rebuild the data types from the official definition files"
task(:xdr) { ruby "tools/generate_xdr.rb" }

task default: :test
