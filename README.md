# ActiveScaffold MCP

[![Build status](https://github.com/activescaffold/active_scaffold_mcp/actions/workflows/ci.yml/badge.svg)](https://github.com/activescaffold/active_scaffold_mcp/actions/workflows/ci.yml)
[![Maintainability](https://qlty.sh/gh/activescaffold/projects/active_scaffold_mcp/maintainability.svg)](https://qlty.sh/gh/activescaffold/projects/active_scaffold_mcp)
[![Code Coverage](https://qlty.sh/gh/activescaffold/projects/active_scaffold_mcp/coverage.svg)](https://qlty.sh/gh/activescaffold/projects/active_scaffold_mcp)
[![Gem Version](https://badge.fury.io/rb/active_scaffold_mcp.svg)](https://badge.fury.io/rb/active_scaffold_mcp)
[![Inline docs](https://inch-ci.org/github/activescaffold/active_scaffold_mcp.svg?branch=main)](https://inch-ci.org/github/activescaffold/active_scaffold_mcp)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](https://opensource.org/licenses/MIT)

`active_scaffold_mcp` generates ActionMCP tools from ActiveScaffold controller configuration.

The built-in generators support list, show, create and update actions.

## Requirements

- Ruby 3.4 or newer
- Rails 8.1 or newer
- Active Scaffold 4.4 or newer
- ActionMCP 0.200 or newer

Add the gem to your application:

```ruby
gem "active_scaffold_mcp", "~> 0.1.3"
```

Association columns use ActiveScaffold's list settings in MCP results. An
unlimited collection (`associated_limit = nil`) is returned as an array. A
positive limit returns `{records: [...], count: N}` when the complete
association fits. A truncated association uses `first_records` instead of
`records`. The count is exact when `associated_number` is enabled; otherwise
MCP loads one extra record and reports a lower bound such as `count: ">3"`.
A zero limit is count-only (or `null` when `associated_number` is disabled).
Singular polymorphic associations also include their human model name as
`model`.

## Registering tools

Use `expose` to register each tool in a controller.

```ruby
active_scaffold :ticket do |config|
  config.mcp.name = :support_tickets
  config.mcp.label = "Support tickets"
  config.mcp.expose :list,
                    description: "Find support tickets using queue filters and pagination.",
                    columns: %i[id subject status customer_id],
                    filter_columns: {status: %i[equal in]},
                    filters: %i[open overdue]
  config.mcp.expose :show,
                    columns: %i[id subject status description],
                    lookup_columns: %i[case_number]
  config.mcp.expose :update, columns: %i[status description]
end
```

`config.mcp.name` is the stable resource name shared by its generated tools.
When omitted, it uses `model.model_name.route_key`. Generators prefix it with
their action, producing names such as `list_support_tickets` and `show_support_ticket`.

`config.mcp.label` is the human-facing resource label shared by exposed
actions. Like ActiveScaffold's list label, it falls back to
`config.core.label(count: 2)`. In the example above the list title is
`List Support tickets`.

Both values can still be overridden for one action. An action-level `name` is
the complete tool identifier rather than a resource name:

```ruby
config.mcp.expose :list,
                  name: :search_support_tickets,
                  label: "Searchable support tickets"
```

ActionMCP's `title` DSL stores `annotations.title`: a human-readable display
name that MCP clients may show. It is separate from `description`, which tells
the model what the tool does. The generated list description also states which
filter categories are available and that `limit` and `page` control pagination.
Set `description` explicitly when business-specific guidance would be more
useful. `name` remains the protocol identifier.

When the ActiveScaffold controller enables `config_list`, generated list tools
also expose `list_view` when configured or saved named views are enabled. The
agent-facing name is translated to ActiveScaffold's `config_list_view`
parameter. A view selects its columns and default sorting. Configured names are
listed in the description and used as the enum when they are the complete set.
When saved views are enabled, the property remains free-form and its description
names a generated `<list tool name>_views` tool. That companion tool returns
authorized configured views and current-user saved views with the exact `value`
to pass as `list_view`. Explicit MCP
`columns:` configuration supplies the default output when `list_view` is
omitted; an explicitly selected view supplies the output columns for that call.

Named-view security methods execute in the generated tool, like other list and
filter hooks. Define them in a shared module and add that module to the MCP list
action's `modules`; the gem does not instantiate the source Rails controller.

Use `expose` to introduce and configure a custom action that does not yet have
an MCP configuration entry:

```ruby
active_scaffold :customer do |config|
  config.mcp.expose :sepa_mandate do |action|
    action.columns = %i[account creditor_identifier]
    action.description = "Create a SEPA mandate"
  end
end
```

### Action defaults and exposure

Action accessors such as `config.mcp.update` configure defaults for every tool
that uses that action. Only `expose` registers tools. The generator runs when
the MCP action module is included in the controller.

```ruby
ActiveScaffold.defaults do |config|
  config.mcp.list.filter_columns = {id: %i[equal in]}
  config.mcp.update.optimistic_lock = :required
  config.mcp.expose :list
  config.mcp.expose :show
end
```

Each controller inherits its own copy of the global defaults and registrations.
This example exposes list and show wherever those actions and MCP are enabled.
Controllers opt into update separately. Use `config.mcp.expose :all` to register
all enabled actions. Each one needs a matching generator.

Controller action defaults override global action defaults. Explicit tool
settings take precedence over both, including when set in an `expose` block.
Each setting replaces the whole inherited value. To extend a list of modules,
use `config.mcp.list.modules = Array(config.mcp.list.modules) | [MyFilter]`.

### Multiple tools for one action

```ruby
active_scaffold :desk_case do |config|
  config.mcp.update.readback_columns = %i[id summary updated_at]
  config.mcp.expose :update,
                    columns: %i[summary description user],
                    modules: DeskCaseMCPUpdate
  config.mcp.expose :update,
                    name: :dispatch_desk_case,
                    columns: %i[summary description user skill_type sla],
                    description: "Dispatch a support ticket",
                    modules: DeskCaseMCPDispatch,
                    idempotent: true
end
```

Both tools use the same ActiveScaffold update permissions and save logic. Each
has its own schema, description, modules, locking mode and idempotency setting.
The example assumes the operation store described under Optional idempotency.

The registration key is the explicit `name` or, when omitted, the action name.
Pass `name:` when calling `expose`. Calling `expose` again with the
same action and optional name preserves its settings for a block to edit.
Supplying additional options replaces its explicit settings. Registration keys
and generated tool names must be unique within a controller.

```ruby
config.mcp.settings_for(:update)                # settings for the unnamed registration
config.mcp.settings_for(:dispatch_desk_case)    # settings for the named registration
config.mcp.setting_for(:dispatch_desk_case, :description)
config.mcp.each_tool do |key, action_name, settings|
  # Inspect each registration enabled in this scaffold.
end
```

Use `setting_for(key, setting)` to read one value and `settings_for(key)` to
read all effective settings for a registration. Both return `nil` for a missing
registration. An action accessor such as `config.mcp.update` reads the action
defaults even when a tool overrides them.

During configuration, reads return independent copies. Tool generation resolves
and deeply freezes each registration's settings. Repeated reads then return the
same frozen values. Set options before generation and treat the settings passed
to custom generators as read-only. Rails development reloads build a fresh
cache for each reloaded controller. Regenerating tools from an unchanged
controller reuses its cache.

Controller behavior that must also apply to an MCP tool should live in a shared
module. Include it in the controller and configure it for the action:

```ruby
module TicketListBehavior
  def list_authorized?
    current_user.has_right?("tickets", "index")
  end

  def beginning_of_chain
    super.where(account_id: current_user.account_id)
  end
end

class TicketsController < ApplicationController
  active_scaffold :ticket do |config|
    # Included in the controller after all ActiveScaffold action modules.
    config.custom_modules << TicketListBehavior

    # Included in the generated list tool after Actions::List.
    config.mcp.expose :list, modules: TicketListBehavior
  end
end
```

Configured modules are included after the ActiveScaffold action module, so they
can override hooks such as `list_authorized?`, `beginning_of_chain`,
`conditions_for_collection`, and named-filter security methods. Keep HTTP-only
methods out of shared modules.

List and show tools delegate their default JSON response to the protected
`render_result` hook after records have been loaded and validated. Override it
in an action's configured `modules` when the tool needs to emit different MCP
content while preserving the generated action's lookup, filtering,
authorization, and error handling:

```ruby
module AttachmentMCPResult
  def render_result
    render(image: encoded_attachment(@record), mime_type: @record.file.type)
  end
end

config.mcp.expose :show, modules: AttachmentMCPResult
```

Record serialization is handled by `ActiveScaffold::MCP::Presenter`, separately
from the ActiveScaffold action modules included by the generated tool. A custom
presenter class may replace it for an action:

```ruby
class TicketMCPPresenter < ActiveScaffold::MCP::Presenter
  # Override presentable_column?, record, or the protected presentation helpers.
end

config.mcp.expose :show, presenter: TicketMCPPresenter
```

A replacement which does not subclass the default presenter must accept the
tool in `initialize`, implement `presentable_column?`, and implement
`record(record, columns, association_counts)`. The presenter exposes its tool
and delegates `active_scaffold_config`, `params`, and `current_user` to it for
presentation which depends on the current invocation. Subclassing the default
presenter is recommended when only part of the standard serialization behavior
needs to change.

Use `presenter_modules` for action-specific presentation behavior without
creating a presenter subclass:

```ruby
module TicketMCPPresentation
  def summary_column(record, _column)
    record.summary.to_s.strip
  end
end

config.mcp.expose :list, presenter_modules: TicketMCPPresentation
config.mcp.expose :show, presenter_modules: TicketMCPPresentation
```

A presenter module may also handle every column configured with a particular
ActiveScaffold UI. List tools dispatch `mcp_list_#{list_ui}`. Show tools first
try `mcp_show_#{show_ui}`, then reuse `mcp_list_#{show_ui}` when there is no
show-specific method, matching ActiveScaffold's UI inheritance. The methods
receive the same record, column, and UI-options inputs used by the corresponding
ActiveScaffold helpers:

```ruby
module AttachmentMCPPresentation
  def mcp_list_paperclip(record, column, ui_options:)
    attachment_metadata(record, column, ui_options)
  end

  def mcp_show_paperclip(record, column, ui_options:)
    attachment_metadata(record, column, ui_options)
  end

  private

  def attachment_metadata(record, column, _ui_options)
    attachment = record.public_send(column.name)
    {filename: attachment.original_filename, content_type: attachment.content_type}
  end
end
```

The default presenter supports ActiveScaffold's Active Storage, Paperclip,
CarrierWave, Dragonfly, and file-column bridges. Attached files are represented
as JSON metadata with the fields available from each backend: `filename`,
`content_type`, `byte_size`, and `updated_at`. Missing fields are omitted,
missing attachments are `null`, and multiple Active Storage attachments are an
array of metadata objects. File contents and expiring download URLs are not
embedded in record JSON.

A `#{column.name}_column` method takes precedence over the `show_ui` handler.
If neither is defined, the presenter uses its standard association or model
attribute serialization.

Each generated action gets its own anonymous presenter subclass when presenter
modules are configured, so the modules do not modify the base presenter or
other MCP tools. `modules` extends the tool's query and authorization behavior;
`presenter_modules` extends only record presentation.

Default filter-column sets can be configured globally:

```ruby
ActiveScaffold.defaults do |config|
  config.mcp.filter_column_sets = {
    foreign_keys: :in,
    timestamps: :range
  }
end
```

`filter_column_sets` requires a hash so every set has an explicit operator; the
gem does not assume whether a foreign key should use equality or membership, or
whether a timestamp should use equality or a range:

```ruby
config.mcp.expose :list,
                  filters: :all,
                  filter_column_sets: {foreign_keys: :in, timestamps: :range}
```

The generated base tool inherits from `ApplicationMCPTool` when that constant is
available, falling back to `ActionMCP::Tool`. It can be configured explicitly
before any generated tools are built:

```ruby
ActiveScaffold.defaults do |config|
  config.mcp.base_tool = "ApplicationMCPTool"
end
```

An application base tool may define the class method
`active_scaffold_tool_authorized?` to filter generated tools for the current
user and apply the same application-level authorization before execution:

```ruby
class ApplicationMCPTool < ActionMCP::Tool
  def self.active_scaffold_tool_authorized?(controller_class:, action_name:, user:)
    user.has_right?(controller_class.controller_path_for_rights, action_name)
  end
end
```

The hook is optional and should be a cheap check independent of tool arguments.
`ActionMCP::Configuration#filtered_tools` applies the active profile first and
then calls it using `ActionMCP::Current.user`. Tools without a class-level
authorization predicate are left unchanged. ActionMCP stores that filtered list
in the session, so a client must reconnect after its permissions change.

Before execution the generated tool checks the hook again inside
ActiveScaffold's current-user context. Action-specific instance checks are then
added by each tool type; for example, list tools also call `list_authorized?`.

When any execution-level authorization check returns `false`, the generated
tool calls the private instance method `unauthorized_tool!` instead of running
`perform`. By default it raises `ActiveScaffold::ActionNotAllowed`. The
configured application base tool may implement the method to use an
application-specific exception or message:

```ruby
class ApplicationMCPTool < ActionMCP::Tool
  private

  def unauthorized_tool!
    raise ActiveScaffold::ActionNotAllowed,
          "You are not allowed to use #{self.class.tool_name}"
  end
end
```

The application implementation replaces the default fallback and should not
call `super`. If it returns normally, the callback still stops before
`perform`; ActionMCP will report the operation as aborted unless the hook has
already reported an error. This hook applies only during execution. Discovery
authorization is handled by the class-level `tool_authorized?` predicate.

### Inspecting registered and authorized tools

`action_mcp:list_tools` reads the complete ActionMCP registry and therefore
lists generated tools without applying profiles or per-user authorization.
`action_mcp:show_profile[profile_name]` calls
`ActionMCP::Configuration#filtered_tools`. If
`active_scaffold_tool_authorized?` requires a user, the generated tools are not
shown because a Rake task does not establish `ActionMCP::Current.user`.

ActionMCP's `show_profile` task accepts only `profile_name`. The gem adds a
prerequisite that can resolve the current user from `MCP_USER=CLASS#ID` before
the original task runs. The class may be namespaced and must respond to `find`;
the gem does not assume a particular user class or persistence library:

```sh
MCP_USER='User#123' bin/rails 'action_mcp:show_profile[primary]'
```

For a namespaced class, use a value such as
`MCP_USER='Accounts::User#123'`. Without `MCP_USER`, the task leaves
`ActionMCP::Current.user` unset and retains ActionMCP's normal behavior.

The full accepted arguments are in each tool's `inputSchema`. ActionMCP can
print all registered schemas as JSON:

```sh
bin/rails action_mcp:apps:schema |
  jq '.tools[] | select(.name == "list_support_tickets")'
```

Known ActiveScaffold actions validate their supported settings. Settings for an
unknown custom action are accepted unless the configured validator implements a
matching validation method:

```ruby
class ApplicationMCPSettingsValidator < ActiveScaffold::MCP::SettingsValidator
  private

  def valid_settings_for_publish?(setting, value)
    setting == :notify && [true, false].include?(value)
  end
end

ActiveScaffold.defaults do |config|
  config.mcp.settings_validator = ApplicationMCPSettingsValidator
end
```

## Create and update tools

By default, `config.mcp.expose :create` and `config.mcp.expose :update` reuse
`config.create.columns` and `config.update.columns`, respectively. An explicit
MCP `columns:` list replaces the form list for that tool. It can include fields
outside the form without changing the form itself.

```ruby
active_scaffold :ticket do |config|
  config.columns[:subject].required = true
  config.create.columns = %i[subject description]
  config.update.columns = %i[subject status]

  config.mcp.expose :show, columns: %i[subject status]
  config.mcp.expose :create, readback_columns: %i[subject status]
  config.mcp.expose :update,
                    columns: %i[status assignee],
                    optimistic_lock: :required
end
```

Here `create_ticket` inherits `subject` and `description`. The override lets
`update_ticket` change `status` and `assignee`, leaving `subject` out of the tool.

The built-in `WriteToolGenerator` supports Active Record models with one primary
key. It flattens form groups and supports scalar database columns, `belongs_to`
and `has_and_belongs_to_many` associations. It skips unsupported form fields
such as virtual columns, `has_one`, `has_many` and reserved arguments.
Explicitly listing an unsupported field
or resolving to no writable fields raises a configuration error.

Create tools require each exposed field for which ActiveScaffold returns
`column.required?(:create)`. This includes explicit column settings such as
`subject` above and requirements ActiveScaffold infers from model validators.
Updates are partial. They require `id` and at least one change, so a client
can omit fields that already have valid values.

For either action, `required_columns:` replaces the default list of required
writable fields. Use scaffold names, so `required_columns: [:assignee]` requires
the `assignee_id` argument. Use `required_columns: []` to disable inference.
Model validations still apply when saving. An omitted field keeps its value
or default. An optional nullable field accepts an explicit JSON null.

Until ActiveScaffold 4.5 is released, use its `master` branch for write tools.
Each write tool uses `column.constraints` to combine the validations for its
action with the validations shared by both actions.
It infers Rails enum keys (including integer-backed enums), static inclusion
lists and form choices, length limits, numeric bounds, decimal scale and
nullability. A field can be optional on update and still reject an explicit
`null`. Record-dependent rules run when the model is saved.

Use `properties:` to override individual keywords for a writable field. Keys
can be scaffold column names or generated argument names. Use only one name
per field. The following example keeps the inferred priority choices and
limits each update to five tag IDs.

```ruby
config.mcp.expose :update,
                  columns: %i[subject priority assignee tags],
                  properties: {
                    subject: {min_length: 1, max_length: 63, description: 'Short ticket subject'},
                    priority: {nullable: false},
                    assignee_id: {minimum: 1},
                    tags: {max_items: 5, items: {minimum: 1}}
                  }
```

Use either `max_length` or `maxLength`. Set an inferred keyword such as
`max_length` to `nil` to remove it. A property's `required:` overrides the
required list for that argument, and `nullable:` controls whether a scalar
accepts JSON null. Overrides do not expose additional columns or change the
model's validations.

For a `has_and_belongs_to_many :tags` association, configure `:tags` in the
form or MCP columns. The generated argument is `tag_ids`. Its array items use
the associated model's primary key type. For example, an update with
`{"id": 42, "tag_ids": [3, 5]}` replaces the links on record 42 with links to
existing tags 3 and 5. Omit `tag_ids` to preserve the links, or pass `[]` to
clear them. Duplicate IDs, unknown IDs, null and nested objects are rejected.
Readback uses the normal association presenter and its configured limit.
Membership changes advance the parent's version when MCP locking is enabled.

Writes use ActiveScaffold's authorization, attribute assignment, validation,
and save hooks. The tool does not run controller callbacks. Supply application
scopes, relationship checks and callbacks such as `before_create_save` through
the action's `modules`. In particular, restrict `beginning_of_chain` to the
records the current user can access and validate allowed association targets.

The response contains the reloaded `record` with its primary key and the
readable fields in `readback_columns` (defaults to the write columns). Use
`readback_columns: []` for just the key. If the record cannot be read, the
response only confirms success. When show is exposed and the key is readable,
`readback` identifies the unnamed show registration if present, otherwise
the first named show tool. A successful create can return the following JSON.

```json
{
  "record": {"id": 42, "subject": "New request", "status": "open"},
  "version": 0,
  "readback": {"tool": "show_ticket", "id": 42}
}
```

### Optimistic locking

By default (`optimistic_lock: :auto`), updates accept an optional
`expected_version` when the model has an Active Record locking column
(normally `lock_version`) or, failing that, `updated_at`. Show and create results
include the readable `version` if any enabled update tool uses locking. Update
results use that tool's own locking setting. Pass the version back unchanged.
Timestamp versions use
UTC with microsecond precision and only detect changes that advance the stored
timestamp. The tool checks the version on the scoped row under a database lock
inside the update transaction. A mismatch returns `VERSION_CONFLICT`.

Use `:required` to require a version on every update, `true` for optional input
with a required backing column, or `false` to disable the MCP check. Auto mode
omits the argument if neither column exists. The other enabled modes raise at
generation time in that case. Active Record's own locking still applies.

### Optional idempotency

Only applications using `idempotent: true` need an operation store. Install it
once before enabling the setting.

```sh
bin/rails generate active_scaffold_mcp:install
bin/rails db:migrate
```

The generator creates `app/models/mcp_operation.rb` and a migration for
`mcp_operations`. The generated `MCPOperation` uses `ApplicationRecord`.
Adjust the migration's bigint `user_id` before migrating if your user IDs use a
different type. Existing applications with a compatible table can include
`ActiveScaffold::MCP::Operation` in their model and skip the generator.

```ruby
config.mcp.create.idempotent = true
config.mcp.update.idempotent = true
```

Each enabled tool requires an authenticated `current_user.id` and a client
UUID in `operation_id`. Use a new UUID for each intentional write. A retry
with the same user, tool, UUID and arguments replays the saved success or
failure. Reusing the UUID with different inputs returns
`IDEMPOTENCY_KEY_REUSED`. A pending operation returns `OPERATION_IN_PROGRESS`.
Operation rows contain the response and a digest of the input. They expire
after seven days and are pruned in batches on writes. Protect this table like
the underlying records. A crash can leave a pending operation, so verify the
record before retrying with a new UUID.

For a handwritten ActionMCP tool, prepend `ActiveScaffold::MCP::IdempotentWrite`
to the concrete class that defines `perform`. Put access checks in callbacks that
run before `perform` so they run again on retries.

## Tool generators

`config.mcp.tool_generator` defaults to an
`ActiveScaffold::MCP::GeneratorFactory`. Generators may be registered for exact
actions or selected from action metadata:

```ruby
ActiveScaffold.defaults do |config|
  factory = config.mcp.tool_generator

  factory.register(DuplicateToolGenerator, actions: :duplicate)

  # Replace the built-in default for create forms, including :create.
  factory.register_default(FormToolGenerator, crud_type: :create, columns: true)

  factory.register_custom(
    DestructiveActionToolGenerator,
    submit_method: :post,
    columns: false,
    destructive: true
  )
end
```

An action-specific generator implements:

```ruby
def self.generate_tool_for(
  controller_class:,
  action_name:,
  action_config:,
  mcp_config:,
  settings:
)
  # Return a generated tool class, an array of tool classes, or nil.
end
```

The factory's `generate_tools_for` method checks exact registrations first.
The built-in exact registrations are `ListToolGenerator` for `:list` and
`ShowToolGenerator` for `:show`. Use `register` to choose a generator for a
specific action.

For actions without an exact registration, the factory checks `register_custom`
rules for custom actions and `register_default` rules for other scaffold actions.
The most specific matching rule wins. Ties go to the last registered rule.

The factory registers `WriteToolGenerator` as the default for scaffold actions
with `crud_type: :create` or `crud_type: :update` and columns supplied by the
form or MCP configuration. This includes plugin forms. The CRUD type selects
`CreateTool` or `UpdateTool` and the corresponding validation context. The
action keeps its own name, columns, permissions and locking settings.

By default these tools run the standard ActiveScaffold create or update flow.
Use `modules:` to customize callbacks or override `perform_write` inside the
write transaction. For example, an update form can call
`load_record_for_update` to load and authorize `@record` and check its version
before applying its own operation. Register a dedicated generator when an
action needs a different input schema.

The list generator builds a read-only subclass of
`ActiveScaffold::MCP::ListTool`. The base list
tool reuses ActiveScaffold's `do_list` and owns execution, pagination,
authorization, and result serialization. The generator builds the concrete
tool metadata, input schema, parameter mappings, and configured extensions.
Generated list tools support:

- Explicit `filter_columns`, with `equal`, `in`, `between`, `null` and their
  negated variants.
- The `foreign_keys`, `dates`, and `timestamps` filter-column sets.
- Selected named list filters or `filters: :all`. Named filters keep their
  ActiveScaffold parameter name (for example, `filter_status`) in the tool schema.
- A `search` argument whenever ActiveScaffold's search action is enabled. It
  uses the configured `config.search.columns` and can be combined with the other
  list filters. Set `config.mcp.list.search = false` to omit it for MCP.
- Configurable output columns plus bounded `limit` and `page` arguments.

When a selected foreign key belongs to a polymorphic association, its type
column is exposed with the same operators. For example, selecting `company_id`
also exposes `company_type` (or `company_id_in` and `company_type_in` when using
the `in` operator).

The model primary key is always included in list and show output, even when it
is omitted from the configured MCP output columns, subject to the same column
and record authorization as every other value. Output columns selected from the
normal list configuration already pass through
ActiveScaffold's class-level visibility checks. Explicit MCP output columns are
checked with the model's `authorized_for?`, and every output value is also
checked with the individual record's `authorized_for?` before serialization.
Association columns have a stable representation: a singular association is
`{"id": ..., "label": ...}` or `null`, and a collection association is an
array of those objects. Labels use the associated record's `to_label`.

### Virtual output columns

When MCP `columns` are not configured explicitly, list and show tools reuse the
visible columns from `config.list.columns` and `config.show.columns`,
respectively. Those ActiveScaffold action columns may include virtual columns
which exist only for the HTML view and are rendered by helpers such as
`status_column(record, column)`.

MCP does not call ActiveScaffold column helpers. They are view-layer methods
which may return HTML, links, images, or other browser-specific output. During
list and show serialization, a non-association column is included only when the
record responds to the column name and that method can be called without
arguments. Consequently, a helper-only virtual column is omitted from the MCP
record instead of being returned as `null`:

```ruby
active_scaffold :device do |config|
  config.list.columns = %i[id name status_badge]
  config.show.columns = %i[id name status_badge]
end

module DevicesHelper
  def status_badge_column(record, column)
    content_tag(:span, record.status, class: "badge")
  end
end
```

In this example, generated list and show results contain `id` and `name`, but
not `status_badge`. The same rule applies when the virtual column is selected
explicitly with `config.mcp.list.columns`, `config.mcp.show.columns`, or the
`columns:` option passed to `config.mcp.expose`.

A virtual column backed by a public model instance method which accepts no
arguments is included, using the method's raw return value rather than a column
helper. Methods with only optional arguments can also be called without
arguments and are included. Model-backed columns whose value is `nil` are still
included as JSON `null`; omission is reserved for columns which are neither
associations nor readable from the record without arguments.

If an MCP tool needs a value which requires arguments or currently exists only
as HTML presentation logic, add a presenter module to the MCP action and define
`<column>_column(record, column)`, following the same naming convention as an
ActiveScaffold column helper. The method should return presentation-independent
data rather than HTML. Select the column for MCP output as usual:

```ruby
config.mcp.expose :show,
                  columns: %i[id status_badge],
                  presenter_modules: DeviceMCPPresentation
```

The result includes the records and ActiveScaffold's pagination metadata. The
total reuses the count already calculated by ActiveScaffold rather than issuing
another count query:

```json
{
  "records": [],
  "page": 2,
  "total_count": 57,
  "total_pages": 3
}
```

The show generator creates a read-only `show_<singular-resource>` tool. By default it
requires `id`, whose JSON type follows the model primary key. Configure
`lookup_columns` to expose alternative identifiers such as `case_number`:

```ruby
config.mcp.show.lookup_columns = %i[case_number]
```

Callers must provide exactly one of `id` or the configured lookup columns. A
lookup must resolve to exactly one record; a missing or ambiguous value returns
an error. Lookup columns are explicit because application-level uniqueness is
often more meaningful than database-index introspection. The tool reuses
ActiveScaffold's filtered query, `do_show`, show authorization, configured show
columns, and the same record and association serialization as list. Its result
contains one record:

```json
{
  "record": {
    "id": 7,
    "name": "Widget 7"
  }
}
```

For example, an `in` comparator creates `<column>_in`, while `between` creates
`<column>_from` and `<column>_to`. These are translated back to the parameter
shape consumed by ActiveScaffold's `conditions_from_params`.

## Upgrading from 0.1.x

- Replace `actions=` or `exposed_actions=` with one `expose` call per action.
  To register all enabled actions, use `config.mcp.expose :all`.
- Action accessors now only set defaults. If you relied on setting
  `config.mcp.list.columns` to register the list tool, add `config.mcp.expose :list`.
- Move `tool.name = ...` out of the block and pass the name directly to
  `expose`, as in `config.mcp.expose :list, name: :search_support_tickets`.
- Replace `exposed?` checks with `each_tool`. For example, to check whether
  any enabled tool uses the list action, use
  `config.mcp.each_tool.any? { |_key, action, _settings| action == :list }`.

## Development

The Servpac application loads the gem from `vendor/active_scaffold_mcp`:

```ruby
gem "active_scaffold_mcp", path: "vendor/active_scaffold_mcp"
```

Run its tests from the gem directory with:

```sh
bundle exec rake test
```
