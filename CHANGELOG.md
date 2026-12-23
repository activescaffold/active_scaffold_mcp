# Changelog

## Unreleased

### Changed

- Register tools with `expose` instead of `actions=` or `exposed_actions=`.
  Use `expose :all` for all enabled actions. Action accessors now set defaults
  without registering tools. Supply tool names through `expose`'s `name:` option.

- Removed `exposed?`. Use `each_tool` to check which actions have enabled tools.

### Added

- Expose the same scaffold action under multiple names with independent settings.
  Inspect registrations with `setting_for(key, setting)`, `settings_for(key)`
  and `each_tool`.
- Cache deeply frozen tool settings per controller at generation time. Reloaded
  controllers resolve their own settings.

- Infer write schemas from ActiveScaffold column constraints and support
  per-field schema overrides with `expose :create` and `expose :update`
  through `properties:`.

- Generate create and update tools with ActiveScaffold authorization and readback
  of persisted values. They inherit form columns unless MCP supplies its own list.
- Infer required create arguments from ActiveScaffold columns. Updates stay
  partial and either action can override its requirements with `required_columns`.
- Assign existing `has_and_belongs_to_many` records using ID arrays in create
  and update tools. An empty array clears links.
- Support optional or required update versions using the model's locking column
  or `updated_at`.
- Support idempotent writes and install their operation store with
  `bin/rails generate active_scaffold_mcp:install`.

## 0.1.3 - 2026-11-17

### Added

- Allow presenter modules to handle ActiveScaffold UIs with
  `mcp_list_<list_ui>` and `mcp_show_<show_ui>` methods.
- Pass the UI-specific options to MCP presenter methods.
- Present Active Storage, Paperclip, CarrierWave, Dragonfly, and file-column
  attachments as structured metadata.

### Changed

- Let show presenters reuse the corresponding list UI method when there is no
  show-specific method, matching ActiveScaffold's UI inheritance.

## 0.1.2 - 2026-10-30

### Added

- Add a protected `render_result` hook to list and show tools so configured
  modules can customize MCP output without replacing tool logic.

### Changed

- Update the documented ActionMCP inspection commands.

## 0.1.1 - 2026-10-21

### Changed

- Require ActiveScaffold 4.4 or newer.
- Document the plugin's runtime requirements and installation.

## 0.1.0 - 2026-10-21

- Initial release with generated read-only list and show tools.
