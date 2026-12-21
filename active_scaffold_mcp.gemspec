# frozen_string_literal: true

gemspec_dir = __dir__ || Dir.pwd
$LOAD_PATH.unshift File.expand_path('lib', gemspec_dir)
require 'active_scaffold/mcp/version'

Gem::Specification.new do |spec|
  spec.name = 'active_scaffold_mcp'
  spec.version = ActiveScaffold::MCP::VERSION
  spec.authors = ['Sergio Cambra']

  spec.summary = 'Expose ActiveScaffold actions as MCP tools'
  spec.description = 'An ActionMCP integration that generates MCP tools from ActiveScaffold configuration.'
  spec.homepage = 'https://github.com/activescaffold/active_scaffold_mcp'
  spec.license = 'MIT'
  spec.required_ruby_version = '>= 3.4'

  spec.files = Dir.chdir(gemspec_dir) do
    Dir['lib/**/*', 'CHANGELOG.md', 'LICENSE.txt', 'README.md']
  end
  spec.require_paths = ['lib']

  spec.add_dependency 'actionmcp', '>= 0.200'
  # Wait for ActiveScaffold 4.5 to ship, then raise this minimum to 4.5 before releasing writable tools.
  spec.add_dependency 'active_scaffold', '>= 4.4'
  spec.add_dependency 'rails', '>= 8.1'
  spec.metadata['rubygems_mfa_required'] = 'true'
end
