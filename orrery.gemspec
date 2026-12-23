# frozen_string_literal: true

require_relative "lib/orrery/version"

Gem::Specification.new do |spec|
  spec.name = "orrery"
  spec.version = Orrery::VERSION
  spec.authors = ["INDUSTRIALIST"]
  spec.summary = "Ruby toolkit for the Stellar network, with smart contracts"
  spec.description = "Read and call Stellar smart contracts, build and sign transactions, and follow events. " \
                     "Contract functions, types and error names are read from the contract itself. No dependencies."
  spec.homepage = "https://orrery.mobin-api.workers.dev"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1"
  spec.files = Dir["lib/**/*.rb"] + %w[xdr/LICENSE LICENSE NOTICE README.md CHANGELOG.md SECURITY.md]
  spec.metadata = { "documentation_uri" => "#{spec.homepage}/guide", "rubygems_mfa_required" => "true",
                    "source_code_uri" => "https://github.com/Robotmac01/orrery", "bug_tracker_uri" => "https://github.com/Robotmac01/orrery/issues" }
end
