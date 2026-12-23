# frozen_string_literal: true

require_relative "lib/orrery/version"

Gem::Specification.new do |spec|
  spec.name = "orrery"
  spec.version = Orrery::VERSION
  spec.authors = ["INDUSTRIALIST"]
  spec.summary = "Ruby toolkit for the Stellar network, with smart contracts"
  spec.description = "Read and call Stellar smart contracts, build and sign transactions, and follow events. " \
                     "Contract functions, types and error names are read from the contract itself. " \
                     "Reads history from Horizon, signs people in with SEP-10, and makes payment links with QR codes."
  spec.homepage = "https://orrery.mobin-api.workers.dev"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1"
  spec.files = Dir["lib/**/*.rb"] + %w[xdr/LICENSE LICENSE NOTICE README.md CHANGELOG.md SECURITY.md]
  # All are pure Ruby. Each is loaded only by the feature that needs it.
  spec.add_dependency "csv", "~> 3.2" # statements for spreadsheets
  spec.add_dependency "jwt", "~> 3.1" # sign in tokens
  spec.add_dependency "rqrcode", ">= 2.2", "< 4" # QR codes for payment links
  spec.add_dependency "tomlrb", ">= 2.0", "< 4" # stellar.toml files
  spec.metadata = { "documentation_uri" => "#{spec.homepage}/guide", "rubygems_mfa_required" => "true",
                    "source_code_uri" => "https://github.com/Robotmac01/orrery", "bug_tracker_uri" => "https://github.com/Robotmac01/orrery/issues" }
end
