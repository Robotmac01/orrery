# frozen_string_literal: true

# Joins the SDK into one file for the browser, in the order lib/orrery.rb loads it.
root = File.expand_path("..", __dir__)
read = ->(path) { File.read(File.join(root, path), encoding: "UTF-8").sub(/\A# frozen_string_literal: true\n/, "") }
main = read.call("lib/orrery.rb")
files = main.scan(/^require_relative "(.+)"$/).flatten.map { |name| read.call("lib/#{name}.rb") }
body = [read.call("site/src/browser.rb"), *files, main.gsub(/^require.*\n/, ""), read.call("site/src/run.rb")].join("\n")
puts "# frozen_string_literal: true\n", body.gsub(/^require "json"\n/, "")
