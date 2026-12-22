# frozen_string_literal: true

source 'https://rubygems.org'

gemspec

# Use master for column constraints until ActiveScaffold 4.5 is released.
gem 'active_scaffold', github: 'activescaffold/active_scaffold', branch: 'master'

gem 'simplecov', '~> 1.3', require: false

group :lint do
  gem 'rubocop', '~> 1.86.0', require: false
  gem 'rubocop-erb', require: false
  gem 'rubocop-performance', require: false
  gem 'rubocop-rails', require: false
end

gem 'sqlite3', '~> 2.0', group: :test
