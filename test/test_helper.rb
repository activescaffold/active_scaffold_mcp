# frozen_string_literal: true

if ENV['COVERAGE'] == 'true'
  require 'simplecov'
  SimpleCov.start
end

require 'minitest/autorun'
require 'active_scaffold_mcp'
# Match the ActiveScaffold engine's deep-freeze exclusions outside a Rails app.
require 'active_scaffold/extensions/ice_nine'
