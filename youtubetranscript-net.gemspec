# frozen_string_literal: true

require_relative "lib/youtubetranscript_net/version"

Gem::Specification.new do |spec|
  spec.name = "youtubetranscript-net"
  spec.version = YouTubeTranscriptNet::VERSION
  spec.authors = ["YouTubeTranscript.net"]
  spec.email = ["dev@youtubetranscript.net"]

  spec.summary = "Ruby client for the YouTubeTranscript.net API."
  spec.description = "Get YouTube transcripts with timestamps, download them as TXT/SRT/VTT, " \
                     "and run bulk batches from Ruby. Standard library only."
  spec.homepage = "https://youtubetranscript.net/docs/api"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1"

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["documentation_uri"] = "https://youtubetranscript.net/docs/api"
  spec.metadata["source_code_uri"] = "https://github.com/youtube-transcript/youtubetranscript-ruby"
  spec.metadata["bug_tracker_uri"] = "https://github.com/youtube-transcript/youtubetranscript-ruby/issues"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.files = Dir["lib/**/*.rb", "README.md", "LICENSE"]
  spec.require_paths = ["lib"]
end
