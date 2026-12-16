# frozen_string_literal: true

source "https://rubygems.org"

# Specify your gem's dependencies in robot_lab.gemspec

gemspec

group :development, :test do
  gem 'aigcm'
  gem 'amazing_print'
  gem "archspec"
  gem 'classifier', '~> 2.3'
  gem "debug"
  gem 'debug_me'
  gem "fasterer"
  gem "flay"
  gem "flog"
  gem 'hashdiff'
  gem "minitest"
  gem "minitest-reporters"
  gem 'ractor_queue'
  gem 'ractor-wrapper'
  gem "rake"
  gem "redis"
  gem "reek"
  gem "robot_lab-document_store"  # , path: "../robot_lab-document_store"
  gem "robot_lab-durable"
  gem "robot_lab-ractor"
  gem "robot_lab-rails"
  gem "rouge"
  gem "rubocop"
  gem "vcr"
  gem "webmock"
end

group :test do
  gem "activerecord", ">= 7.0"
  gem "activesupport", ">= 7.0"
  gem "railties", ">= 7.0"
  gem "simplecov", require: false
  gem "sqlite3"
end

# tokenizers (via robot_lab-document_store -> fastembed) has no release that
# builds on Ruby 4.1 yet. Upstream master already carries the fix (magnus 0.9,
# rb-sys 0.9.130); this fork branch pins that commit. Building from git needs a
# Rust toolchain, so older Rubies keep using the precompiled release.
# Remove once tokenizers > 0.7.0 is released.
if Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("4.1")
  gem "tokenizers", github: "MadBomber/robot_lab-tokenizer", branch: "ruby-4.1"
end
