# frozen_string_literal: true

require_relative "lib/orrery/version"

Gem::Specification.new do |spec|
  spec.name = "orrery"
  spec.version = Orrery::VERSION
  spec.authors = ["INDUSTRIALIST"]
  spec.summary = "Ruby toolkit for the Stellar network, with smart contracts"
  spec.description = "Read and call Stellar smart contracts, build and sign transactions, and follow events. " \
                     "Contract functions, types and error names are read from the contract itself. No dependencies."
  spec.homepage = "https://github.com/Robotmac01/orrery"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1"
  spec.files = Dir["lib/**/*.rb"] + Dir["xdr/*"] + %w[LICENSE NOTICE README.md CHANGELOG.md SECURITY.md]
  spec.metadata = { "source_code_uri" => spec.homepage, "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
                    "rubygems_mfa_required" => "true" }
end
