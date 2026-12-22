# frozen_string_literal: true

require 'test_helper'
require 'active_record'
require 'rails/generators'
require 'active_scaffold/extensions/unsaved_associated'
require 'active_scaffold/extensions/unsaved_record'

class ApplicationRecord < ActiveRecord::Base
  self.abstract_class = true
  include ActiveScaffold::ActiveRecordPermissions::ModelUserAccess::Model
  include ActiveScaffold::UnsavedAssociated
  include ActiveScaffold::UnsavedRecord
end

class WriteWidget < ApplicationRecord
  belongs_to :owner, class_name: 'WriteWidget', optional: true
  has_and_belongs_to_many :tags, class_name: 'WriteTag'
  has_and_belongs_to_many :categories, class_name: 'WriteCategory'
  has_many :children, class_name: 'WriteWidget', foreign_key: :owner_id, inverse_of: :owner
  enum :state, {draft: 0, published: 1}, prefix: true
  validates :name, presence: true
  validates :code, length: {in: 2..16}, allow_nil: true
  validates :score, numericality: {greater_than: 0, less_than_or_equal_to: 10}, allow_nil: true, on: :create

  def tags_authorized_for_update?
    name != 'restricted'
  end

  def authorized_for_update?
    name != 'locked'
  end

  def authorized_for_publish?
    name != 'restricted'
  end

  def note_authorized_for_update?
    name != 'restricted'
  end

  def note_authorized_for_read?
    name != 'private'
  end
end

class WriteTag < ApplicationRecord
  def to_label
    name
  end
end

class WriteCategory < ApplicationRecord
end

class TimestampWidget < ApplicationRecord
  has_and_belongs_to_many :tags, class_name: 'WriteTag'
end

class PlainWidget < ApplicationRecord
end

class ActiveScaffold::Config::SubmitWidget < ActiveScaffold::Config::Form
  self.crud_type = :create
end

class ActiveScaffold::Config::Publish < ActiveScaffold::Config::Form
  self.crud_type = :update
end

class WriteToolTest < Minitest::Test
  User = Data.define(:id)

  def setup
    ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:')
    connection = ActiveRecord::Base.connection
    connection.create_table(:write_widgets) do |t|
      t.string :name, null: false
      t.string :note
      t.string :code, limit: 9
      t.integer :state
      t.decimal :score, precision: 8, scale: 2
      t.boolean :enabled, default: true
      t.bigint :owner_id
      t.integer :lock_version, default: 0, null: false
      t.timestamps
    end
    connection.create_table(:write_tags) { |t| t.string :name }
    connection.create_join_table(:write_tags, :write_widgets)
    connection.create_join_table(:write_tags, :timestamp_widgets)
    connection.create_table(:write_categories, id: :string)
    connection.create_join_table(:write_categories, :write_widgets, column_options: {type: :string})
    connection.create_table(:timestamp_widgets) do |t|
      t.string :name
      t.timestamps
    end
    connection.create_table(:plain_widgets) { |t| t.string :name }
    @previous_user = ActionMCP::Current.user
    ActionMCP::Current.user = User.new(4)
    @core = scaffold(:write_widget, %i[name note enabled owner])
  end

  def teardown
    ActiveScaffold::Registry.user_settings.clear
    ActionMCP::Current.user = @previous_user
    ActiveRecord::Base.connection_pool.disconnect!
  end

  def test_generated_actions_use_scaffold_forms_and_return_persisted_readback
    extension = Module.new do
      def after_create_save(record)
        record.class.find(record.id).update!(note: 'stored')
      end
    end
    show, create, update = generate(
      show: {name: :get_widget, columns: [:name]},
      create: {columns: %i[name enabled], required_columns: [:name], readback_columns: %i[name note enabled],
               modules: [extension]},
      update: [:note]
    )
    assert_equal 'create_write_widget', create.tool_name
    assert_equal 'update_write_widget', update.tool_name
    refute_predicate create, :read_only?
    refute_predicate create, :idempotent?
    assert_equal ['name'], create.input_schema[:required]
    assert_equal %w[id expected_version note], update.input_schema[:properties].keys
    assert_predicate create.call(enabled: true), :error?
    assert_predicate create.call(name: 'illegal', note: 'hidden'), :error?
    assert_equal 0, WriteWidget.count

    result = payload(create.call(name: 'sample', enabled: false))
    widget = WriteWidget.sole
    assert_equal({'id' => widget.id, 'name' => 'sample', 'enabled' => false, 'note' => 'stored'}, result['record'])
    assert_equal({'tool' => 'get_widget', 'id' => widget.id}, result['readback'])
    assert_equal widget.lock_version, result['version']
    assert_equal result['version'], payload(show.call(id: widget.id))['version']
    assert_predicate update.call(id: widget.id), :error?
    assert_nil payload(update.call(id: widget.id, note: nil)).fetch('record').fetch('note')
    assert_equal 'sample', widget.reload.name
    assert_nil widget.note
  end

  def test_only_updates_require_a_changed_field
    @core = scaffold(:timestamp_widget, [:name])
    create, update = generate(create: [:name], update: [:name])
    assert_operator create, :<, ActiveScaffold::MCP::CreateTool
    assert_operator update, :<, ActiveScaffold::MCP::UpdateTool

    id = payload(create.call).fetch('record').fetch('id')
    assert_error(update.call(id:), 'Provide at least one field to update')
  end

  def test_write_defaults_use_plugin_crud_types_and_form_columns
    @core.actions.add :submit_widget, :publish
    @core.submit_widget.columns = %i[name score]
    @core.publish.columns = [:state]
    extension = Module.new do
      def before_create_save(record)
        record.note = action_name
      end
    end
    show, submit, publish = generate(show: [:name], submit_widget: {modules: [extension]},
                                     publish: {optimistic_lock: :required})
    assert_operator submit, :<, ActiveScaffold::MCP::CreateTool
    assert_equal ['name'], submit.input_schema[:required]
    assert_equal 0, submit.input_schema.dig(:properties, 'score', :exclusiveMinimum)
    assert_operator publish, :<, ActiveScaffold::MCP::UpdateTool
    assert_equal 'publish_write_widget', publish.tool_name
    assert_equal %w[id expected_version state], publish.input_schema[:properties].keys

    result = payload(submit.call(name: 'sample', score: 2))
    widget = WriteWidget.sole
    assert_equal 'submit_widget', widget.note
    assert_equal 2, widget.score
    version = payload(show.call(id: widget.id)).fetch('version')
    assert_equal result.fetch('version'), version
    assert_predicate publish.call(id: widget.id, state: 'published'), :error?
    payload(publish.call(id: widget.id, state: 'published', expected_version: version))
    assert_predicate widget.reload, :state_published?
    restricted = WriteWidget.create!(name: 'restricted')
    assert_error(publish.call(id: restricted.id, state: 'published', expected_version: 0), 'No accessible record found')
  end

  def test_custom_write_can_skip_field_validation_and_reuse_authorized_version_check
    extension = Module.new do
      protected

      def perform_write
        load_record_for_update(crud_type: :update, action: :publish)
        self.successful = @record.update(state: :published)
      end
    end
    @core.actions << :publish
    @core.publish.columns = [:state]
    publish = generate(publish: {modules: [extension]}).sole
    publish.skip_callback :validate, :before, :at_least_one_update

    widget = WriteWidget.create!(name: 'sample', state: :draft)
    restricted = WriteWidget.create!(name: 'restricted', state: :draft)
    assert_error(publish.call(id: restricted.id), 'No accessible record found')
    assert_predicate restricted.reload, :state_draft?
    assert_error(publish.call(id: widget.id, expected_version: 1), 'VERSION_CONFLICT')
    assert_predicate widget.reload, :state_draft?
    assert_equal 'published', payload(publish.call(id: widget.id, expected_version: 0)).dig('record', 'state')
  end

  def test_scoped_updates_and_authorization
    scope = Module.new do
      def beginning_of_chain
        super.where(enabled: true)
      end
    end
    update = generate(update: {columns: %i[name note], modules: [scope]}).sole
    locked = WriteWidget.create!(name: 'locked')
    restricted = WriteWidget.create!(name: 'restricted')
    hidden = WriteWidget.create!(name: 'hidden', enabled: false)
    [locked, restricted, hidden].each do |widget|
      assert_predicate update.call(id: widget.id, name: 'overwrite', note: 'no', expected_version: 0), :error?
      assert_nil widget.reload.note
      refute_equal 'overwrite', widget.name
    end
    private_record = WriteWidget.create!(name: 'private')
    result = payload(update.call(id: private_record.id, note: 'secret'))
    refute result['record'].key?('note')
    refute result.key?('readback')
    assert_equal 'secret', private_record.reload.note
  end

  def test_association_uses_foreign_key_argument
    owner = WriteWidget.create!(name: 'owner')
    create = generate(create: {columns: %i[name owner], readback_columns: [:name]}).sole
    assert_equal %w[name owner_id], create.input_schema[:properties].keys
    result = payload(create.call(name: 'child', owner_id: owner.id))
    child = WriteWidget.find(result['record']['id'])
    assert_equal owner, child.owner
    update = generate(update: {columns: [:owner], readback_columns: []}).sole
    assert_predicate update.call(id: child.id, owner_id: -1), :error?
    assert_equal owner, child.reload.owner
    assert_predicate update.call(id: child.id, owner_id: nil), :success?
    assert_nil child.reload.owner
  end

  def test_habtm_ids_assign_replace_and_clear_existing_links
    @core.create.columns.add :tags
    @core.columns[:tags].associated_limit = nil
    first = WriteTag.create!(name: 'first')
    second = WriteTag.create!(name: 'second')
    create, update = generate(create: {required_columns: [:tags]}, update: %i[name tags])
    schema = create.input_schema
    assert_includes schema[:required], 'tag_ids'
    assert_equal 'array', schema.dig(:properties, 'tag_ids', :type)
    assert_equal 'integer', schema.dig(:properties, 'tag_ids', :items, :type)
    assert_predicate create.call(name: 'missing'), :error?
    created = payload(create.call(name: 'widget', tag_ids: [first.id, second.id]))
    widget = WriteWidget.sole
    assert_equal [first.id, second.id], widget.tag_ids.sort
    assert_equal [first.id, second.id], created.dig('record', 'tags').pluck('id').sort
    payload(update.call(id: widget.id, name: 'renamed'))
    assert_equal [first.id, second.id], widget.reload.tag_ids.sort
    version = widget.lock_version
    result = payload(update.call(id: widget.id, expected_version: version, tag_ids: [second.id]))
    assert_equal [second.id], widget.reload.tag_ids
    assert_equal version + 1, result['version']
    assert_error(update.call(id: widget.id, expected_version: version, tag_ids: []), 'VERSION_CONFLICT')
    assert_equal [second.id], widget.reload.tag_ids
    assert_empty payload(update.call(id: widget.id, tag_ids: [])).dig('record', 'tags')
    assert_empty widget.reload.tag_ids
    assert_equal 2, WriteTag.count
  end

  def test_habtm_membership_changes_advance_timestamp_versions
    @core = scaffold(:timestamp_widget, [:tags])
    update = generate(update: {readback_columns: []}).sole
    tag = WriteTag.create!(name: 'new')
    widget = TimestampWidget.create!(updated_at: 1.day.ago)
    version = widget.updated_at.utc.iso8601(6)
    result = payload(update.call(id: widget.id, tag_ids: [tag.id], expected_version: version))
    refute_equal version, result['version']
    assert_equal widget.reload.updated_at.utc.iso8601(6), result['version']
    unchanged = payload(update.call(id: widget.id, tag_ids: [tag.id], expected_version: result['version']))
    assert_equal result['version'], unchanged['version']
    assert_error(update.call(id: widget.id, tag_ids: [], expected_version: version), 'VERSION_CONFLICT')
    assert_equal [tag.id], widget.reload.tag_ids
  end

  def test_invalid_or_unauthorized_habtm_changes_preserve_existing_links
    tag = WriteTag.create!(name: 'one')
    widget = WriteWidget.create!(name: 'widget', tags: [tag])
    update = generate(update: {columns: %i[name tags], readback_columns: []}).sole
    assert_error(update.call(id: widget.id, tag_ids: [tag.id, -1]), 'Tags')
    [nil, tag.id, [tag.id.to_s], [{id: tag.id}], [tag.id, tag.id]].each do |ids|
      assert_predicate update.call(id: widget.id, tag_ids: ids), :error?, ids.inspect
      assert_equal [tag.id], widget.reload.tag_ids
    end
    assert_error(update.call(id: widget.id, tag_ids: [], name: ' '), 'Name')
    assert_equal [tag.id], widget.reload.tag_ids
    widget.update!(name: 'restricted')
    assert_error(update.call(id: widget.id, tag_ids: []), 'not allowed')
    assert_equal [tag.id], widget.reload.tag_ids
    assert_raises(ArgumentError) { generate(update: [:children]) }
  end

  def test_habtm_with_string_keys_uses_singular_association_name_and_target_type
    WriteCategory.create!(id: 'blue')
    create = generate(create: {columns: %i[name categories], readback_columns: []}).sole
    assert_equal 'string', create.input_schema.dig(:properties, 'category_ids', :items, :type)
    assert_predicate create.call(name: 'sample', category_ids: [' ']), :error?
    payload(create.call(name: 'sample', category_ids: ['blue']))
    assert_equal ['blue'], WriteWidget.sole.category_ids
  end

  def test_lock_version_precedence_and_optional_updates
    update = generate(update: [:name]).sole
    widget = WriteWidget.create!(name: 'old')
    assert_equal 'integer', update.input_schema.dig(:properties, 'expected_version', :type)
    assert_equal 1, payload(update.call(id: widget.id, expected_version: 0, name: 'new'))['version']
    assert_error(update.call(id: widget.id, expected_version: 0, name: 'stale'), 'VERSION_CONFLICT')
    assert_equal 'new', widget.reload.name
    assert_equal 2, payload(update.call(id: widget.id, name: 'newer'))['version']
  end

  def test_timestamp_fallback_round_trips_microseconds_and_accepts_equivalent_offset
    @core = scaffold(:timestamp_widget, [:name])
    show, update = generate(show: [:name], update: {columns: [:name], optimistic_lock: :required})
    widget = TimestampWidget.create!(name: 'old', updated_at: Time.iso8601('2025-01-01T10:00:00.123456Z'))
    version = payload(show.call(id: widget.id))['version']
    assert_equal '2025-01-01T10:00:00.123456Z', version
    assert_equal 'date-time', update.input_schema.dig(:properties, 'expected_version', :format)
    arguments = {id: widget.id, name: 'new'}
    assert_predicate update.call(arguments), :error?
    assert_predicate update.call(**arguments, expected_version: 'invalid'), :error?
    assert_error(update.call(**arguments, expected_version: '2025-01-01T10:00:00.123455Z'), 'VERSION_CONFLICT')
    assert_equal 'old', widget.reload.name
    result = payload(update.call(**arguments, expected_version: '2025-01-01T11:00:00.123456+01:00'))
    assert_equal widget.reload.updated_at.utc.iso8601(6), result['version']
    assert_equal 'new', widget.name
  end

  def test_disabled_and_missing_versions
    update = generate(update: {columns: [:name], optimistic_lock: false}).sole
    refute update.input_schema[:properties].key?('expected_version')
    @core = scaffold(:plain_widget, [:name])
    update = generate(update: [:name]).sole
    refute update.input_schema[:properties].key?('expected_version')
    widget = PlainWidget.create!(name: 'old')
    refute payload(update.call(id: widget.id, name: 'new')).key?('version')
    assert_raises(ArgumentError) { generate(update: {columns: [:name], optimistic_lock: :required}) }
  end

  def test_write_actions_default_to_their_own_form_columns
    @core.create.columns = [:name]
    @core.create.columns.add_subgroup('Details') { |group| group.add :note, :enabled }
    @core.update.columns = [:note]
    create, update = generate(create: {}, update: {})

    assert_equal %w[name note enabled], create.input_schema[:properties].keys
    assert_equal ['name'], create.input_schema[:required]
    assert_equal %w[id expected_version note], update.input_schema[:properties].keys
    record = payload(create.call(name: 'sample', enabled: false))['record']
    assert_equal %w[id name note enabled], record.keys
    assert_equal false, record['enabled']
    assert_predicate update.call(id: record['id'], name: 'outside'), :error?
    changed = payload(update.call(id: record['id'], note: 'saved'))['record']
    assert_equal({'id' => record['id'], 'note' => 'saved'}, changed)
  end

  def test_create_infers_required_arguments_from_the_exposed_scaffold_columns
    @core.columns[:note].required = [:update]
    @core.columns[:owner].required = [:create]
    @core.columns[:tags].required = true
    @core.columns[:enabled].required = true
    create, update = generate(create: %i[name note owner tags], update: %i[name note owner tags])

    assert_equal %w[name owner_id tag_ids], create.input_schema[:required]
    assert_equal 'integer', create.input_schema.dig(:properties, 'owner_id', :type)
    assert_predicate create.call(name: 'sample', tag_ids: []), :error?
    assert_equal ['id'], update.input_schema[:required]
    widget = WriteWidget.create!(name: 'sample')
    payload(update.call(id: widget.id, note: 'changed'))
    assert_equal 'changed', widget.reload.note
  end

  def test_required_columns_replaces_inference_for_creates_and_can_require_update_arguments
    create, update = generate(create: {required_columns: [:note]}, update: {required_columns: [:enabled]})

    assert_equal ['note'], create.input_schema[:required]
    assert_predicate create.call(name: 'missing note'), :error?
    assert_equal %w[id enabled], update.input_schema[:required]
    assert_predicate update.from_wire(id: 1, name: 'missing enabled'), :invalid?

    optional = generate(create: {required_columns: []}).sole
    assert_empty Array(optional.input_schema[:required])
    assert_predicate optional.from_wire(note: 'no name'), :valid?
    assert_error(optional.call(note: 'no name'), 'Name')
  end

  def test_expose_overrides_properties_by_column_or_argument
    @core.mcp.actions = {}
    @core.mcp.expose :update, columns: %i[note owner tags], properties: {
      'note' => {description: 'Public note', min_length: 2, maxLength: 8, nullable: false, required: true},
      owner_id: {minimum: 1}, tags: {max_items: 2, items: {minimum: 1}}
    }
    update = ActiveScaffold::MCP::GeneratorFactory.new.generate_tools_for(Class.new, @core.mcp).sole
    properties = update.input_schema[:properties]
    assert_equal %w[id note], update.input_schema[:required]
    assert_equal({description: 'Public note', type: 'string', minLength: 2, maxLength: 8}, properties['note'])
    assert_equal 1, properties.dig('owner_id', :minimum)
    assert_equal 2, properties.dig('tag_ids', :maxItems)
    assert_equal({type: 'integer', minimum: 1}, properties.dig('tag_ids', :items))
    assert_predicate update.from_wire(id: 1, note: 'x'), :invalid?
    assert_predicate update.from_wire(id: 1, note: 'ok', tag_ids: [1, 2, 3]), :invalid?
    assert_predicate update.from_wire(id: 1, note: 'ok', tag_ids: [1]), :valid?
  end

  def test_nullable_type_override_keeps_the_argument_cast_and_form_formats
    @core.columns[:note].form_ui = :email
    create = generate(create: {columns: %i[owner note], required_columns: [:owner],
                               properties: {owner: {type: %w[integer null]}}}).sole
    assert_equal 'email', create.input_schema.dig(:properties, 'note', :format)
    assert_equal %w[integer null], create.input_schema.dig(:properties, 'owner_id', :type)
    assert_equal 7, create.from_wire(owner_id: 7).owner_id
    assert_predicate create.from_wire(owner_id: nil), :valid?
  end

  def test_rejects_invalid_property_configuration
    assert_raises(ArgumentError) { generate(create: {properties: {name: :string}}) }
    assert_raises(ArgumentError) { generate(update: {properties: {unknown: {minimum: 1}}}) }
    assert_raises(ArgumentError) { generate(update: {properties: {owner: {}, owner_id: {}}}) }
    assert_raises(ArgumentError) { generate(update: {properties: {name: {nullable: :no}}}) }
    assert_raises(ArgumentError) { generate(update: {columns: [:tags], properties: {tags: {items: 1}}}) }
    assert_raises(ArgumentError) { generate(update: {columns: [:tags], properties: {tags: {type: 'string'}}}) }
  end

  def test_infers_action_specific_constraints_and_enum_keys
    @core.columns[:note].form_ui = [:radio, {options: ['small', %w[Large large]]}]
    fields = %i[name code note state score]
    create, update = generate(create: fields, update: fields)
    properties = create.input_schema[:properties]
    assert_equal 1, properties.dig('name', :minLength)
    assert_equal 2, properties.dig('code', :minLength)
    assert_equal 9, properties.dig('code', :maxLength)
    assert_equal ['small', 'large', nil], properties.dig('note', :enum)
    assert_equal ['draft', 'published', nil], properties.dig('state', :enum)
    assert_equal %w[string null], properties.dig('state', :type)
    assert_equal 0, properties.dig('score', :exclusiveMinimum)
    assert_equal 10, properties.dig('score', :maximum)
    assert_equal 0.01, properties.dig('score', :multipleOf)
    refute update.input_schema[:properties]['score'].key?(:exclusiveMinimum)
    assert_equal 'string', update.input_schema.dig(:properties, 'name', :type)
    assert_predicate create.from_wire(name: 'valid', state: 'bad'), :invalid?
    assert_predicate create.from_wire(name: 'valid', score: 0), :invalid?
    assert_predicate create.from_wire(name: 'valid', code: 'a'), :invalid?
    payload(create.call(name: 'valid', state: 'draft', score: 1.25, note: nil))
    assert_equal 'draft', WriteWidget.sole.state
  end

  def test_overrides_replace_or_remove_individual_inferred_keywords
    create = generate(create: {columns: %i[name code state], properties: {
                        name: {required: false}, code: {min_length: nil, max_length: 4},
                        state: {enum: ['published'], nullable: false}
                      }}).sole
    assert_empty Array(create.input_schema[:required])
    properties = create.input_schema[:properties]
    refute properties['code'].key?(:minLength)
    assert_equal 4, properties.dig('code', :maxLength)
    assert_equal ['published'], properties.dig('state', :enum)
    assert_equal 'string', properties.dig('state', :type)
  end

  def test_explicit_mcp_columns_support_an_empty_scaffold_form
    @core.create.columns = []
    @core.update.columns = []
    create, update = generate(create: [:name], update: [:note])
    id = payload(create.call(name: 'sample')).fetch('record').fetch('id')
    payload(update.call(id:, note: 'saved'))
    assert_equal 'saved', WriteWidget.find(id).note
  end

  def test_explicit_mcp_columns_replace_form_columns_for_schema_assignment_and_readback
    @core.create.columns = %i[name enabled]
    @core.update.columns = [:enabled]
    create, update = generate(create: %i[name note], update: [:note])

    assert_equal %w[name note], create.input_schema[:properties].keys
    assert_equal %w[id expected_version note], update.input_schema[:properties].keys
    record = payload(create.call(name: 'sample', note: 'created'))['record']
    assert_equal 'created', record['note']
    refute record.key?('enabled')
    assert_predicate update.call(id: record['id'], enabled: false), :error?
    changed = payload(update.call(id: record['id'], note: 'updated'))['record']
    assert_equal 'updated', changed['note']
    assert_equal 'updated', WriteWidget.find(record['id']).note
    restricted = WriteWidget.create!(name: 'restricted')
    assert_error(update.call(id: restricted.id, note: 'denied'), 'not allowed')
    assert_nil restricted.reload.note
    assert_equal %i[name enabled], @core.create.columns.to_a
    assert_equal [:enabled], @core.update.columns.to_a
  end

  def test_default_columns_skip_unsupported_fields_and_protect_reserved_arguments
    @core.update.columns = %i[id name virtual_badge lock_version updated_at owner]
    update = generate(update: {}).sole
    assert_equal %w[id expected_version name owner_id], update.input_schema[:properties].keys
    assert_raises(ArgumentError) { generate(update: [:virtual_badge]) }
    assert_raises(ArgumentError) { generate(update: {required_columns: [:virtual_badge]}) }
  end

  def test_rejects_bad_settings_and_unsupported_columns
    assert_raises(ArgumentError) { generate(create: {columns: [:name], idempotent: 'yes'}) }
    assert_raises(ArgumentError) { generate(update: {columns: [:name], optimistic_lock: :bad}) }
    assert_raises(ArgumentError) { generate(update: []) }
    assert_raises(ArgumentError) { generate(create: [:created_at]) }
    assert_raises(ArgumentError) { generate(create: {columns: [:name], required_columns: [:note]}) }
    @core.update.columns.add :lock_version
    assert_raises(ArgumentError) { generate(update: [:lock_version]) }
  end

  def test_install_generator_and_idempotent_retries
    install_store
    indexes = ActiveRecord::Base.connection.indexes(:mcp_operations)
    assert(indexes.any? { |index| index.unique && index.columns == %w[tool_name user_id operation_id] })
    create = generate(create: {columns: %i[name note], idempotent: true}).sole
    assert_predicate create, :idempotent?
    assert_equal 'uuid', create.input_schema.dig(:properties, 'operation_id', :format)
    assert_predicate create.call(name: 'missing'), :error?
    assert_predicate create.call(name: 'bad', operation_id: 'invalid'), :error?
    arguments = {name: 'one', note: nil, operation_id: SecureRandom.uuid}
    first = create.call(arguments)
    assert_predicate first, :success?, first.to_h.inspect
    assert_equal first.to_h, create.call(arguments.to_a.reverse.to_h).to_h
    assert_error(create.call(arguments.except(:note)), 'IDEMPOTENCY_KEY_REUSED')
    assert_equal 1, WriteWidget.count
    operation = MCPOperation.sole
    operation.update!(status: 'pending')
    assert_error(create.call(arguments), 'OPERATION_IN_PROGRESS')
    operation.update!(expires_at: 1.day.ago)
    assert_predicate create.call(arguments), :success?
    assert_equal 2, WriteWidget.count
    ActionMCP::Current.user = User.new(5)
    assert_predicate create.call(arguments), :success?
    assert_equal 3, WriteWidget.count
    assert_equal 2, MCPOperation.count
  end

  def test_failed_write_is_replayed_without_resaving
    install_store
    update = generate(update: {columns: [:name], idempotent: true}).sole
    arguments = {id: WriteWidget.create!(name: 'old').id, name: ' ', operation_id: SecureRandom.uuid}
    first = update.call(arguments)
    assert_error(first, 'Name')
    assert_equal 'failed', MCPOperation.sole.status
    assert_equal first.to_h, update.call(arguments).to_h
    assert_equal 'old', WriteWidget.sole.name
  end

  private

  def scaffold(model, columns)
    core = ActiveScaffold::Config::Core.new(model)
    core.actions << :mcp
    core.create.columns = columns
    core.update.columns = columns
    core
  end

  def generate(**actions)
    @core.mcp.actions = actions
    ActiveScaffold::MCP::GeneratorFactory.new.generate_tools_for(Class.new, @core.mcp)
  end

  def install_store
    Dir.mktmpdir do |dir|
      capture_io do
        Rails::Generators.invoke('active_scaffold_mcp:install', [], destination_root: dir)
        load Dir["#{dir}/db/migrate/*_create_mcp_operations.rb"].sole
        CreateMCPOperations.migrate(:up)
        load "#{dir}/app/models/mcp_operation.rb"
      end
    end
  end

  def payload(response)
    assert_predicate response, :success?, response.to_h.inspect
    JSON.parse(response.to_h.dig(:content, 0, :text))
  end

  def assert_error(response, message)
    assert_predicate response, :error?
    assert_includes response.to_h.dig(:content, 0, :text), message
  end
end
