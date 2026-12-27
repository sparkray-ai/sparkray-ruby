# frozen_string_literal: true

require_relative "lib/sparkray/version"

Gem::Specification.new do |spec|
  spec.name = "sparkray"
  spec.version = SparkRay::VERSION
  spec.authors = ["SparkRay"]
  spec.email = ["engineering@sparkray.ai"]

  spec.summary = "Official zero-dependency Ruby SDK for the SparkRay multimodal AI API."
  spec.description = "Run image, video, audio, and language models behind one API with direct USD pay-as-you-go metering and exact BigDecimal spend-cap guards."
  spec.homepage = "https://sparkray.ai"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1.0"

  spec.metadata = {
    "homepage_uri" => "https://sparkray.ai",
    "source_code_uri" => "https://github.com/sparkray-ai/sparkray-ruby",
    "documentation_uri" => "https://sparkray.ai/docs",
    "bug_tracker_uri" => "https://github.com/sparkray-ai/sparkray-ruby/issues",
    "changelog_uri" => "https://github.com/sparkray-ai/sparkray-ruby/blob/main/CHANGELOG.md",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir[
    "lib/**/*.rb",
    "README.md",
    "LICENSE",
    "SECURITY.md",
    "CHANGELOG.md"
  ]
  spec.require_paths = ["lib"]
end
