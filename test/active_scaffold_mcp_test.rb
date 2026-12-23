# frozen_string_literal: true

require 'test_helper'
require 'active_support/core_ext/module/attribute_accessors_per_thread'

class ActiveScaffoldMCPTest < Minitest::Test
  Pager = Data.define(:count, :number_of_pages)

  def test_has_a_version
    refute_nil ActiveScaffold::MCP::VERSION
  end

  def test_base_tool_is_abstract
    assert_predicate ActiveScaffold::MCP::Tool, :abstract?
  end

  def test_base_tool_has_no_parent_scaffold
    tool = Class.new(ActiveScaffold::MCP::Tool).new

    assert_nil tool.send(:nested)
    refute tool.send(:nested?)
  end

  def test_list_filter_authorization_can_check_parent_scaffold
    tool_class = Class.new(ActiveScaffold::MCP::ListTool) do
      def scoped_parent?
        nested&.association&.scope
      end
    end
    tool = tool_class.new
    filter = ActiveScaffold::DataStructures::Filter.new(:filter, :links)
    filter.add(:all, security_method: :scoped_parent?)
    filter.add(:own)

    refute tool.send(:filter_allowed?, filter[:all])
    assert tool.send(:filter_allowed?, filter[:own])
  end

  def test_base_tool_supports_active_scaffold_result_state_and_flash
    tool = Class.new(ActiveScaffold::MCP::Tool).new

    assert tool.send(:successful?)
    tool.send(:successful=, false)
    refute tool.send(:successful?)

    tool.flash[:warning] = 'Check this record'
    assert_equal ['Check this record'], tool.flash.messages
  end

  def test_base_tool_uses_top_level_action_controller_parameters
    created_nested_action_controller = !ActiveScaffold.const_defined?(:ActionController, false)
    ActiveScaffold.const_set(:ActionController, Module.new) if created_nested_action_controller
    tool = Class.new(ActiveScaffold::MCP::Tool).new

    assert_instance_of ::ActionController::Parameters, tool.params
  ensure
    ActiveScaffold.send(:remove_const, :ActionController) if created_nested_action_controller
  end

  def test_base_tool_uses_action_mcp_current_user
    previous_user = ActionMCP::Current.user
    user = Object.new
    ActionMCP::Current.user = user

    tool = Class.new(ActiveScaffold::MCP::Tool).new

    assert_same user, tool.send(:current_user)
    refute_respond_to ActiveScaffold::Config::MCP, :current_user
  ensure
    ActionMCP::Current.user = previous_user
  end

  def test_profile_user_resolves_class_and_id
    user = Object.new
    user_class = Class.new do
      define_singleton_method(:find) do |id|
        raise 'unexpected id' unless id == '201'

        user
      end
    end
    Object.const_set(:MCPTestUser, user_class)

    assert_same user, ActiveScaffold::MCP::ProfileUser.resolve('MCPTestUser#201')
  ensure
    Object.send(:remove_const, :MCPTestUser) if Object.const_defined?(:MCPTestUser, false)
  end

  def test_profile_user_rejects_invalid_references
    error = assert_raises(ActiveScaffold::MCP::ProfileUser::InvalidReference) do
      ActiveScaffold::MCP::ProfileUser.resolve('User')
    end
    assert_includes error.message, 'CLASS#ID'

    error = assert_raises(ActiveScaffold::MCP::ProfileUser::InvalidReference) do
      ActiveScaffold::MCP::ProfileUser.resolve('MissingMCPUser#201')
    end
    assert_includes error.message, 'class does not exist'
  end

  def test_base_tool_allows_missing_base_tool_authorization_hook
    tool_class = Class.new(ActiveScaffold::MCP::Tool)

    assert tool_class.tool_authorized?(Object.new)
  end

  def test_base_tool_logs_and_notifies_an_exception_before_action_mcp_hides_it
    previous_logger = Rails.logger
    previous_application = Rails.application
    application = Struct.new(:config).new(Struct.new(:filter_parameters).new([:token]))
    Rails.define_singleton_method(:application) { application }
    logged = []
    logger = Object.new
    logger.define_singleton_method(:error) { |message| logged << message }
    notified = nil
    tool_class = Class.new(ActiveScaffold::MCP::Tool) do
      tool_name 'failing_active_scaffold_tool'
    end
    tool_class.abstract!
    tool = tool_class.new
    tool.instance_variable_set(:@_wire_arguments, {'case_number' => 'S0000007', 'token' => 'secret'})
    tool.define_singleton_method(:notify_active_scaffold_exception) { |exception| notified = exception }
    exception = RuntimeError.new('visible in the server log')
    exception.set_backtrace(["list_tool.rb:10:in 'perform'"])

    Rails.logger = logger
    tool.send(:report_active_scaffold_exception, exception)

    assert_equal 'visible in the server log', notified.message
    assert_includes logged.join("\n"), 'failing_active_scaffold_tool failed'
    assert_includes logged.join("\n"), '"case_number" => "S0000007"'
    assert_includes logged.join("\n"), '"token" => "[FILTERED]"'
    refute_includes logged.join("\n"), 'secret'
    assert_includes logged.join("\n"), 'visible in the server log'
  ensure
    Rails.logger = previous_logger
    Rails.define_singleton_method(:application) { previous_application }
  end

  def test_base_tool_reports_generic_action_not_allowed_to_mcp_without_notifying
    notified = false
    tool_class = Class.new(ActiveScaffold::MCP::Tool) do
      self.mcp_action_name = :update
      tool_name 'denied_active_scaffold_tool'

      def perform
        raise ActiveScaffold::ActionNotAllowed
      end
    end
    tool = tool_class.new
    tool.define_singleton_method(:notify_active_scaffold_exception) { |_exception| notified = true }

    response = tool.call

    assert response.error?
    assert_equal true, response.to_h[:isError]
    assert_includes response.to_h.dig(:content, 0, :text),
                    'The requested update action is not allowed for the current user or request context.'
    refute notified
  end

  def test_list_tool_reports_selected_list_view_not_allowed_to_mcp
    tool_class = Class.new(ActiveScaffold::MCP::ListTool) do
      self.mcp_action_name = :list
      tool_name 'denied_active_scaffold_list_tool'

      def tool_authorized?
        true
      end

      def perform
        params[:config_list_view] = 'Quick List'
        raise ActiveScaffold::ActionNotAllowed
      end
    end

    response = tool_class.new.call

    assert response.error?
    assert_equal true, response.to_h[:isError]
    assert_includes response.to_h.dig(:content, 0, :text), 'List view "Quick List" is not allowed for the current user.'
  end

  def test_base_tool_reuses_parameter_filter_until_configuration_changes
    previous_application = Rails.application
    filter_parameters = [:token]
    application = Struct.new(:config).new(Struct.new(:filter_parameters).new(filter_parameters))
    Rails.define_singleton_method(:application) { application }

    first_filter = ActiveScaffold::MCP::Tool.parameter_filter

    assert_same first_filter, ActiveScaffold::MCP::Tool.parameter_filter

    filter_parameters << :password

    refute_same first_filter, ActiveScaffold::MCP::Tool.parameter_filter
  ensure
    Rails.define_singleton_method(:application) { previous_application }
  end

  def test_base_tool_class_authorization_hook_receives_tool_context
    calls = []
    controller_class = Class.new
    tool_class = Class.new(ActiveScaffold::MCP::Tool) do
      self.active_scaffold_controller_class = controller_class
      self.mcp_action_name = :list

      define_singleton_method(:active_scaffold_tool_authorized?) do |**arguments|
        calls << arguments
        false
      end
    end
    user = Object.new

    refute tool_class.tool_authorized?(user)
    assert_equal(
      [{controller_class: controller_class, action_name: :list, user: user}],
      calls
    )
  end

  def test_filtered_tools_keeps_manual_and_authorized_tools
    item = Struct.new(:klass)
    manual_tool = Class.new
    authorized_tool = Class.new do
      def self.tool_authorized?
        true
      end
    end
    denied_tool = Class.new do
      def self.tool_authorized?
        false
      end
    end
    base_configuration = Class.new do
      attr_accessor :tools

      def filtered_tools
        tools
      end
    end
    configuration_class = Class.new(base_configuration) do
      prepend ActiveScaffold::MCP::FilteredTools
    end
    configuration = configuration_class.new
    configuration.tools = [item.new(manual_tool), item.new(authorized_tool), item.new(denied_tool)]

    assert_equal [manual_tool, authorized_tool], configuration.filtered_tools.map(&:klass)
  end

  def test_mcp_action_config_is_resolved_by_active_scaffold
    assert_equal 'MCP', 'mcp'.camelize
    assert_operator ActiveScaffold::Config::MCP, :<, ActiveScaffold::Config::Base
    assert_same ActiveScaffold::Config::MCP, ActiveScaffold::Config::Core.config_class(:mcp)
  end

  def test_mcp_config_stores_settings_per_action
    core = Struct.new(:model_id).new(:customers)
    config = ActiveScaffold::Config::MCP.new(core)

    assert_nil config.settings_for(:list)

    config.expose :list, columns: %i[id name status],
                         filter_columns: {id: :in, status: %i[equal in]},
                         filters: %i[open overdue]
    config.expose :show, %i[id name status]
    config.expose(:update, columns: %i[name status])

    assert_nil config.settings_for(:delete)
    assert_equal %i[id name status], config.settings_for(:list)[:columns]
    assert_equal({id: :in, status: %i[equal in]}, config.settings_for(:list)[:filter_columns])
    assert_equal %i[open overdue], config.settings_for(:list)[:filters]
    assert_equal({columns: %i[id name status]}, config.settings_for(:show))
    assert_equal({columns: %i[name status]}, config.settings_for(:update))
  end

  def test_mcp_config_inherits_resource_name_and_plural_label_from_core
    model_name = Struct.new(:route_key).new('desk_cases')
    core = Struct.new(:model_id, :model) do
      def label(options)
        raise 'expected plural label' unless options == {count: 2}

        'Desk cases'
      end
    end.new(:desk_cases, Struct.new(:model_name).new(model_name))
    config = ActiveScaffold::Config::MCP.new(core)

    assert_equal 'desk_cases', config.name
    assert_equal 'Desk cases', config.label

    config.name = :tickets
    config.label = 'Support tickets'

    assert_equal 'tickets', config.name
    assert_equal 'Support tickets', config.label
  end

  def test_action_modules_are_validated_and_normalized
    extension = Module.new
    core = Struct.new(:model_id).new(:customers)
    config = ActiveScaffold::Config::MCP.new(core)

    config.expose(:list, modules: extension)

    assert_equal [extension], config.settings_for(:list)[:modules]
    assert_raises(ActiveScaffold::MCP::SettingsValidator::InvalidSetting) do
      config.list.modules = [extension, Object.new]
    end
  end

  def test_presenter_and_presenter_modules_are_validated_and_normalized
    presenter_class = Class.new(ActiveScaffold::MCP::Presenter)
    presenter_extension = Module.new
    core = Struct.new(:model_id).new(:customers)
    config = ActiveScaffold::Config::MCP.new(core)

    config.expose :list, presenter: presenter_class, presenter_modules: presenter_extension

    assert_same presenter_class, config.settings_for(:list)[:presenter]
    assert_equal [presenter_extension], config.settings_for(:list)[:presenter_modules]
    assert_raises(ActiveScaffold::MCP::SettingsValidator::InvalidSetting) do
      config.list.presenter = Object.new
    end
    assert_raises(ActiveScaffold::MCP::SettingsValidator::InvalidSetting) do
      config.list.presenter_modules = [presenter_extension, Object.new]
    end
  end

  def test_tool_name_and_label_are_common_settings
    core = Struct.new(:model_id).new(:customers)
    config = ActiveScaffold::Config::MCP.new(core)

    config.expose :list,
                  name: :list_tickets,
                  label: :Tickets,
                  description: :'Search the support ticket queue'

    assert_nil config.settings_for(:list)
    settings = config.settings_for('list_tickets')
    assert_equal 'list_tickets', settings[:name]
    assert_equal 'Tickets', settings[:label]
    assert_equal 'Search the support ticket queue', settings[:description]
    assert_raises(ActiveScaffold::MCP::SettingsValidator::InvalidSetting) { config.expose :show, name: '' }
    assert_raises(ArgumentError) { config.show.name = 'renamed' }
    assert_raises(ArgumentError) { config.expose(:show) { |tool| tool.name = 'renamed' } }
  end

  def test_per_action_dsl_sets_defaults_without_exposing_tools
    core = generator_factory_core(list: nil, show: nil)
    config = ActiveScaffold::Config::MCP.new(core)

    config.list.columns = %i[id name]
    config.list.filters = :all
    config.list.search = false
    config.show.columns = %i[id name description]
    config.show.lookup_columns = %i[case_number]

    assert_empty config.each_tool.to_a
    assert_nil config.settings_for(:list)
    assert_nil config.settings_for(:show)
    assert_equal %i[id name], config.list.columns
    assert_equal :all, config.list.filters
    assert_equal false, config.list.search
    assert_equal %i[id name description], config.show.columns
    assert_equal %i[case_number], config.show.lookup_columns
    assert_raises(ActiveScaffold::MCP::SettingsValidator::InvalidSetting) { config.list.search = :auto }
  end

  def test_custom_action_settings_are_validated_when_validator_defines_a_method
    validations = 0
    validator_class = Class.new(ActiveScaffold::MCP::SettingsValidator) do
      define_method(:valid_settings_for_publish?) do |setting, _value|
        validations += 1
        setting == :notify
      end
      private :valid_settings_for_publish?
    end
    previous_validator = ActiveScaffold::Config::MCP.settings_validator
    ActiveScaffold::Config::MCP.settings_validator = validator_class
    core = Struct.new(:model_id).new(:customers)
    config = ActiveScaffold::Config::MCP.new(core)
    config.expose :publish

    config.publish.notify = true
    assert config.publish.notify
    assert_equal 1, validations
    assert_raises(ActiveScaffold::MCP::SettingsValidator::InvalidSetting) do
      config.publish.columns = %i[id]
    end
  ensure
    ActiveScaffold::Config::MCP.settings_validator = previous_validator
  end

  def test_unknown_custom_action_accepts_settings_by_default
    core = Struct.new(:model_id).new(:customers)
    config = ActiveScaffold::Config::MCP.new(core)
    config.expose :archive
    config.archive.retention_days = 30

    assert_equal 30, config.archive.retention_days
  end

  def test_expose_yields_config_for_an_unknown_custom_action
    core = Struct.new(:model_id).new(:customers)
    config = ActiveScaffold::Config::MCP.new(core)

    returned_config = config.expose :sepa_mandate do |action|
      action.columns = %i[account creditor_identifier]
      action.description = 'Create a SEPA mandate'
    end

    assert_instance_of ActiveScaffold::MCP::ActionConfig, returned_config
    assert_equal :sepa_mandate, returned_config.action_name
    assert_equal %i[account creditor_identifier], config.settings_for(:sepa_mandate).fetch(:columns)
    assert_equal 'Create a SEPA mandate', config.settings_for(:sepa_mandate).fetch(:description)
  end

  def test_global_exposures_and_action_defaults_are_independent
    with_mcp_defaults do |global|
      permissions, local = Array.new(2) { Module.new }
      ActiveScaffold.defaults do |config|
        config.mcp.list.modules = permissions
        config.mcp.expose :list, filters: :all
        config.mcp.expose :show
        config.mcp.update.optimistic_lock = :required
        config.mcp.update.idempotent = true
      end

      core = Struct.new(:model_id).new(:customers)
      config = global.new(core)
      assert_nil config.settings_for(:update)
      config.list.modules = config.list.modules | [local]
      config.show.columns = %i[id name]
      config.update.readback_columns = [:id]
      config.expose :update, columns: [:name]
      config.expose :update, name: 'dispatch', idempotent: false
      assert_equal({filters: :all, modules: [permissions, local]}, config.settings_for(:list))
      assert_equal %i[id name], config.settings_for(:show)[:columns]
      assert_equal({optimistic_lock: :required, idempotent: true, readback_columns: [:id], columns: [:name]},
                   config.settings_for(:update))
      assert_equal({optimistic_lock: :required, idempotent: false, readback_columns: [:id], name: 'dispatch'},
                   config.settings_for(:dispatch))
      assert_equal [permissions], global.new(core).list.modules
      assert_nil global.new(core).show.columns
    end
  end

  def test_named_tool_block_uses_action_validation_and_isolated_settings
    with_mcp_defaults do |global|
      global.list.columns = [:id]
      global.expose :list, name: :tickets do |tool|
        tool.filter_columns = {status: [:equal]}
      end
      config = global.new(Struct.new(:model_id).new(:customers))
      config.expose :list, name: 'tickets' do |tool|
        assert_equal :list, tool.action_name
        assert_equal [:id], tool.columns
        tool.columns = tool.columns | [:name]
        assert_raises(ActiveScaffold::MCP::SettingsValidator::InvalidSetting) { tool.lookup_columns = [:name] }
      end
      config.expose :list, name: :other
      settings = config.settings_for(:tickets)
      settings[:filter_columns][:status] << :in
      assert_equal %i[id name], config.settings_for(:tickets)[:columns]
      assert_equal [:equal], config.settings_for(:tickets).dig(:filter_columns, :status)
      assert_equal [:id], config.settings_for(:other)[:columns]
      assert_equal [:id], global.settings_for(:tickets)[:columns]
      assert_nil global.settings_for(:other)
    end
  end

  def test_registration_conflicts_and_removed_setters
    config = ActiveScaffold::Config::MCP.new(Struct.new(:model_id).new(:customers))
    [config, ActiveScaffold::Config::MCP].each do |owner|
      refute_respond_to owner, :actions=
      refute_respond_to owner, :exposed_actions=
    end
    config.expose :update
    assert_raises(ArgumentError) { config.expose :show, name: :update }
    assert_raises(ArgumentError) { config.expose :update, name: :all }
    assert_equal({}, config.settings_for(:update))
    assert_nil config.settings_for(:show)
  end

  def test_resolved_settings_validator_is_cached
    initializations = 0
    validator_class = Class.new(ActiveScaffold::MCP::SettingsValidator) do
      define_method(:initialize) { initializations += 1 }
    end
    previous_validator = ActiveScaffold::Config::MCP.settings_validator
    ActiveScaffold::Config::MCP.settings_validator = validator_class

    first = ActiveScaffold::Config::MCP.resolved_settings_validator
    second = ActiveScaffold::Config::MCP.resolved_settings_validator

    assert_same first, second
    assert_equal 1, initializations
  ensure
    ActiveScaffold::Config::MCP.settings_validator = previous_validator
  end

  def test_filter_column_sets_are_class_defaults_for_list
    previous_sets = ActiveScaffold::Config::MCP.filter_column_sets
    ActiveScaffold::Config::MCP.filter_columns_sets = {foreign_keys: :in, timestamps: :range}
    core = Struct.new(:model_id).new(:customers)
    config = ActiveScaffold::Config::MCP.new(core)
    config.expose :list, name: :tickets, columns: %i[id name]

    assert_equal(
      {foreign_keys: :in, timestamps: :range},
      config.settings_for(:tickets)[:filter_column_sets]
    )
  ensure
    ActiveScaffold::Config::MCP.filter_column_sets = previous_sets
  end

  def test_filter_column_sets_require_explicit_operators
    core = Struct.new(:model_id).new(:customers)
    config = ActiveScaffold::Config::MCP.new(core)

    error = assert_raises(ArgumentError) do
      config.expose :list, filter_column_sets: %i[foreign_keys timestamps]
    end

    assert_includes error.message, 'filter_column_sets must be a hash'
    assert_includes error.message, '{foreign_keys: :in, timestamps: :range}'
  end

  def test_defaults_block_and_class_action_dsl
    with_mcp_defaults do |global|
      ActiveScaffold.defaults do |config|
        config.mcp.filter_column_sets = {foreign_keys: :in}
        config.mcp.list.columns = %i[id name]
      end

      assert_equal({foreign_keys: :in}, global.filter_column_sets)
      assert_equal %i[id name], global.list.columns
      assert_nil global.settings_for(:list)
    end
  end

  def test_all_actions_can_be_exposed
    core = generator_factory_core(list: nil, custom_actions: {custom_action: Object.new})
    config = ActiveScaffold::Config::MCP.new(core)

    config.expose :all

    assert_equal %i[list custom_action], config.each_tool.to_a.map(&:first)
  end

  def test_expose_all_includes_named_variants_and_respects_action_defaults
    core = generator_factory_core(list: generator_factory_action_config(:read, [:id]),
                                  show: generator_factory_action_config(:read, [:id]))
    config = ActiveScaffold::Config::MCP.new(core)
    config.expose :all, label: 'All'
    config.list.columns = [:id]
    config.expose :list, name: :search_widgets, label: 'Search'
    config.expose :show, columns: [:name]

    assert_equal %i[search_widgets show list], config.each_tool.to_a.map(&:first)
    assert_equal({columns: [:id], label: 'All'}, config.settings_for(:list))
    assert_equal({columns: [:id], label: 'Search', name: 'search_widgets'}, config.settings_for(:search_widgets))
    assert_equal({columns: [:name], label: 'All'}, config.settings_for(:show))

    config.expose :show, name: :list
    assert_raises(ArgumentError) { config.each_tool.to_a }
  end

  def test_including_action_module_calls_the_tool_generator
    calls = []
    action_config = Object.new
    scaffold_config = Struct.new(:mcp).new(action_config)
    controller = Class.new do
      define_singleton_method(:active_scaffold_config) { scaffold_config }
    end
    previous_generator = ActiveScaffold::Config::MCP.tool_generator
    generator = Object.new
    generator.define_singleton_method(:generate_tools_for) { |*args| calls << args }
    ActiveScaffold::Config::MCP.tool_generator = generator

    controller.include ActiveScaffold::Actions::MCP

    assert_equal [[controller, action_config]], calls
  ensure
    ActiveScaffold::Config::MCP.tool_generator = previous_generator
  end

  def test_generator_factory_prefers_explicit_action_generator
    generated_arguments = []
    explicit_generator = Object.new
    explicit_generator.define_singleton_method(:generate_tool_for) do |**arguments|
      generated_arguments << arguments
      :list_tool
    end
    fallback_generator = generator_returning(:fallback_tool)
    factory = ActiveScaffold::MCP::GeneratorFactory.new
    factory.register(fallback_generator, actions: :show)
    factory.register(explicit_generator, actions: :list)
    core = generator_factory_core(
      list: generator_factory_action_config(:read, %i[id name]),
      show: generator_factory_action_config(:read, %i[id name])
    )
    mcp_config = generator_factory_mcp_config(core, list: {}, show: {})

    tools = factory.generate_tools_for(Class.new, mcp_config)

    assert_equal %i[list_tool fallback_tool], tools
    assert_equal :list, generated_arguments.first[:action_name]
    assert_same mcp_config, generated_arguments.first[:mcp_config]
  end

  def test_generator_factory_registers_builtin_show_generator
    generators = ActiveScaffold::MCP::GeneratorFactory.new.instance_variable_get(:@action_generators)

    assert_same ActiveScaffold::MCP::ShowToolGenerator, generators[:show]
  end

  def test_generator_factory_skips_exposed_actions_disabled_in_the_scaffold
    generator = Object.new
    generator.define_singleton_method(:generate_tool_for) { |**| flunk 'list generator must not be called' }
    factory = ActiveScaffold::MCP::GeneratorFactory.new
    factory.register(generator, actions: :list)
    core = generator_factory_core(show: generator_factory_action_config(:read, %i[id name]))
    mcp_config = generator_factory_mcp_config(core, list: {})

    assert_empty factory.generate_tools_for(Class.new, mcp_config)
  end

  def test_explicit_and_later_default_generators_override_write_defaults
    factory = ActiveScaffold::MCP::GeneratorFactory.new
    factory.register(generator_returning(:publish_tool), actions: :publish)
    factory.register_default(generator_returning(:form_tool), crud_type: :update, columns: true)
    core = generator_factory_core(publish: generator_factory_action_config(:update, [:state]),
                                  update: generator_factory_action_config(:update, [:name]))
    config = generator_factory_mcp_config(core, publish: {}, update: {})

    assert_equal %i[publish_tool form_tool], factory.generate_tools_for(Class.new, config)
  end

  def test_generator_factory_selects_most_specific_crud_rule
    factory = ActiveScaffold::MCP::GeneratorFactory.new
    factory.register_default(generator_returning(:generic_tool))
    factory.register_default(generator_returning(:read_columns_tool), crud_type: :read, columns: true)
    core = generator_factory_core(details: generator_factory_action_config(:read, %i[id name]))
    mcp_config = generator_factory_mcp_config(core, details: {})

    assert_equal [:read_columns_tool], factory.generate_tools_for(Class.new, mcp_config)
  end

  def test_generator_factory_supports_future_custom_action_rules
    custom_config = Struct.new(:submit_method, :columns, :destructive).new(:post, %i[reason], true)
    core = generator_factory_core({}, custom_actions: {archive: custom_config})
    mcp_config = generator_factory_mcp_config(core, archive: {})
    factory = ActiveScaffold::MCP::GeneratorFactory.new
    factory.register_custom(
      generator_returning(:destructive_form_tool),
      submit_method: :post,
      columns: true,
      destructive: true
    )

    assert_equal [:destructive_form_tool], factory.generate_tools_for(Class.new, mcp_config)
  end

  def test_list_tool_generator_builds_filter_schema_and_active_scaffold_params
    id_column = Struct.new(:name, :type).new('id', :integer)
    customer_column = Struct.new(:name, :type).new('customer_id', :integer)
    company_column = Struct.new(:name, :type).new('company_id', :integer)
    company_type_column = Struct.new(:name, :type).new('company_type', :string)
    created_column = Struct.new(:name, :type).new('created_at', :datetime)
    model_name = Struct.new(:route_key) do
      def human(count:)
        count == 2 ? 'Widgets' : 'Widget'
      end
    end.new('widgets')
    model = Struct.new(:model_name).new(model_name)
    reflection = Struct.new(:foreign_key, :foreign_type) do
      def polymorphic?
        true
      end
    end.new('company_id', 'company_type')
    model.define_singleton_method(:reflect_on_all_associations) do |macro|
      macro == :belongs_to ? [reflection] : []
    end
    core = Struct.new(:model, :_columns_hash, :columns, :actions).new(
      model,
      {
        'id' => id_column,
        'customer_id' => customer_column,
        'company_id' => company_column,
        'company_type' => company_type_column,
        'created_at' => created_column
      },
      [],
      [:list]
    )
    configure_active_record_core(core)
    mcp_config = list_mcp_config(core)
    action_config = Struct.new(:per_page, :filters).new(20, [])
    settings = {
      columns: %i[id created_at],
      filter_columns: {id: %i[equal in], created_at: :between},
      filter_column_sets: {foreign_keys: :in}
    }

    controller_class = Class.new
    tool_class = ActiveScaffold::MCP::ListToolGenerator.generate_tool_for(
      controller_class: controller_class,
      action_name: :list,
      action_config: action_config,
      mcp_config: mcp_config,
      settings: settings
    )

    assert_operator tool_class, :<, ActiveScaffold::MCP::ListTool
    assert_same controller_class, tool_class.active_scaffold_controller_class
    assert_includes tool_class.ancestors, ActiveScaffold::Actions::List
    assert_equal 'list_widgets', tool_class.tool_name
    assert_equal(
      %w[id id_in created_at_from created_at_to customer_id_in company_id_in company_type_in limit page],
      tool_class._schema_properties.keys
    )

    tool = tool_class.new(
      id_in: [1, 2],
      created_at_from: '2026-01-01T00:00:00Z',
      created_at_to: '2026-01-31T23:59:59Z',
      customer_id_in: [3, 4],
      company_id_in: [5],
      company_type_in: ['Customer']
    )
    assert_equal [1, 2], tool.params[:id]
    assert_equal '2026-01-01T00:00:00Z..2026-01-31T23:59:59Z', tool.params[:created_at]
    assert_equal [3, 4], tool.params[:customer_id]
    assert_equal [5], tool.params[:company_id]
    assert_equal ['Customer'], tool.params[:company_type]
  end

  def test_list_tool_generator_exposes_named_filter_without_an_extra_prefix
    filter = ActiveScaffold::DataStructures::Filter.new(:filter_status, :select)
    filter.add(:not_closed)
    tool_class = build_list_tool_class(filters: :all, action_filters: [filter])

    assert_includes tool_class._schema_properties.keys, 'filter_status'
    refute_includes tool_class._schema_properties.keys, 'filter_filter_status'
    assert_includes tool_class.description, 'named list filters'
    assert_equal(
      "Apply the filter_status list filter. When omitted, the server uses the default option 'not_closed'",
      tool_class._schema_properties.dig('filter_status', :description)
    )
    assert_equal 'not_closed', tool_class.new(filter_status: 'not_closed').params[:filter_status]
  end

  def test_list_tool_generator_warns_when_named_filter_may_be_disallowed
    filter = ActiveScaffold::DataStructures::Filter.new(:filter_status, :select)
    filter.description = 'Choose which records to list'
    filter.add(:open)
    filter.add(:all, security_method: :all_allowed?)

    tool_class = build_list_tool_class(filters: :all, action_filters: [filter])

    assert_equal(
      "Choose which records to list. When omitted, the server uses the default option 'open'. " \
      'These options may be disallowed in the current context: all',
      tool_class._schema_properties.dig('filter_status', :description)
    )

    filter.define_singleton_method(:security_method_set?) { true }
    tool_class = build_list_tool_class(filters: :all, action_filters: [filter])
    assert_equal(
      "Choose which records to list. When omitted, the server uses the default option 'open'. " \
      'This filter may be disallowed in the current context',
      tool_class._schema_properties.dig('filter_status', :description)
    )
  end

  def test_list_tool_generator_rejects_named_filter_conflicting_with_a_column_filter
    option = Struct.new(:name).new(:open)
    filter = Struct.new(:name, :description, :default_option, :options) do
      include Enumerable

      def each(&)
        options.each(&)
      end
    end.new(:id, nil, :open, [option])

    error = assert_raises(ArgumentError) do
      build_list_tool_class(filter_columns: {id: :equal}, filters: :all, action_filters: [filter])
    end
    assert_includes error.message, 'conflicts with an MCP column filter'
  end

  def test_show_tool_generator_builds_required_primary_key_schema_and_params
    tool_class = build_show_tool_class(columns: %i[id name])

    assert_operator tool_class, :<, ActiveScaffold::MCP::ShowTool
    assert_includes tool_class.ancestors, ActiveScaffold::Actions::Show
    assert_equal 'show_widget', tool_class.tool_name
    assert_equal 'Show Widget', tool_class.title
    assert_equal %w[id], tool_class._schema_properties.keys
    assert_equal ['id'], tool_class._required_properties
    assert_equal 'integer', tool_class._schema_properties.dig('id', :type)
    assert_equal 7, tool_class.new(id: 7).params[:id]
  end

  def test_show_tool_uses_shared_record_serialization
    column = presenter_column_class(:name, :association).new(:name, nil)
    record = Struct.new(:name) do
      def authorized_for?(_options)
        true
      end
    end.new('Widget 7')
    rendered = nil
    tool = build_show_tool_class.new(id: 7)
    tool.define_singleton_method(:do_show) { @record = record }
    tool.define_singleton_method(:mcp_output_columns) { [column] }
    tool.define_singleton_method(:render) { |text:| rendered = JSON.parse(text) }

    tool.perform

    assert_equal({'record' => {'name' => 'Widget 7'}}, rendered)
  end

  def test_show_tool_allows_a_configured_module_to_override_result_rendering
    record = Object.new
    rendered_record = nil
    extension = Module.new do
      define_method(:render_result) { rendered_record = @record }
    end
    tool = build_show_tool_class(modules: [extension]).new(id: 7)
    tool.define_singleton_method(:do_show) { @record = record }
    tool.define_singleton_method(:render) { flunk 'default rendering must be replaceable' }

    tool.perform

    assert_same record, rendered_record
  end

  def test_show_tool_flattens_grouped_output_columns
    column = presenter_column_class(:name, :association).new(:name, nil)
    action_columns = Object.new
    action_columns.define_singleton_method(:visible_columns) do |options = {}|
      options[:flatten] ? [column] : [self]
    end
    config = Struct.new(:show).new(Struct.new(:columns).new(action_columns))
    tool = build_show_tool_class.new(id: 7)
    tool.define_singleton_method(:active_scaffold_config) { config }

    assert_equal [column], tool.send(:mcp_default_output_columns)
  end

  def test_show_tool_generator_supports_exactly_one_lookup_column
    tool_class = build_show_tool_class(columns: %i[name], lookup_columns: %i[case_number])

    assert_equal %w[id case_number], tool_class._schema_properties.keys
    assert_empty tool_class._required_properties
    assert_includes tool_class.description, 'by id or case number'
    assert_includes tool_class.description, 'exactly one of `id` or `case_number`'
    assert_equal 'Case number of the Widget to return', tool_class._schema_properties.dig('case_number', :description)
    refute tool_class.new.valid?
    refute tool_class.new(id: 7, case_number: 'S0000007').valid?
    assert tool_class.new(case_number: 'S0000007').valid?
    assert_equal 'S0000007', tool_class.new(case_number: 'S0000007').params[:case_number]
  end

  def test_show_lookup_columns_use_shared_json_schema_types_and_formats
    tool_class = build_show_tool_class(lookup_columns: %i[active reported_at])

    assert_equal 'boolean', tool_class._schema_properties.dig('active', :type)
    assert_equal 'string', tool_class._schema_properties.dig('reported_at', :type)
    assert_equal 'date-time', tool_class._schema_properties.dig('reported_at', :format)
  end

  def test_show_tool_resolves_lookup_column_to_primary_key
    where_arguments = []
    relation = Object.new
    relation.define_singleton_method(:where) do |arguments|
      where_arguments << arguments
      relation
    end
    relation.define_singleton_method(:limit) do |value|
      raise 'unexpected limit' unless value == 2

      relation
    end
    relation.define_singleton_method(:pluck) do |column|
      raise 'unexpected primary key' unless column == :id

      [7]
    end
    resolved_id = nil
    rendered = nil
    tool = build_show_tool_class(lookup_columns: %i[case_number]).new(case_number: 'S0000007')
    tool.define_singleton_method(:beginning_of_chain) { relation }
    tool.define_singleton_method(:filtered_query) { flunk 'lookup resolution must not apply list filters' }
    tool.define_singleton_method(:do_show) do
      resolved_id = params[:id]
      @record = Object.new
    end
    tool.define_singleton_method(:mcp_output_columns) { [] }
    tool.define_singleton_method(:render) { |text:| rendered = JSON.parse(text) }

    tool.perform

    assert_equal [{case_number: 'S0000007'}], where_arguments
    assert_equal 7, resolved_id
    assert_equal({'record' => {}}, rendered)
  end

  def test_show_tool_reports_an_ambiguous_lookup_to_mcp
    relation = Object.new
    relation.define_singleton_method(:where) { |_arguments| relation }
    relation.define_singleton_method(:limit) { |_value| relation }
    relation.define_singleton_method(:pluck) { |_column| [7, 8] }
    tool = build_show_tool_class(lookup_columns: %i[case_number]).new(case_number: 'duplicate')
    tool.define_singleton_method(:beginning_of_chain) { relation }
    tool.define_singleton_method(:do_show) { flunk 'show must not run for an ambiguous lookup' }
    tool.define_singleton_method(:with_active_scaffold_context) { |&block| block.call }

    response = tool.call

    assert response.error?
    assert_equal true, response.to_h[:isError]
    assert_includes response.to_h.dig(:content, 0, :text), 'More than one record found for case_number'
    assert_includes response.to_h.dig(:content, 0, :text), 'use id instead'
  end

  def test_show_tool_reports_a_missing_lookup_to_mcp
    relation = Object.new
    relation.define_singleton_method(:where) { |_arguments| relation }
    relation.define_singleton_method(:limit) { |_value| relation }
    relation.define_singleton_method(:pluck) { |_column| [] }
    tool = build_show_tool_class(lookup_columns: %i[case_number]).new(case_number: 'missing')
    tool.define_singleton_method(:beginning_of_chain) { relation }
    tool.define_singleton_method(:do_show) { flunk 'show must not run for a missing lookup' }
    tool.define_singleton_method(:with_active_scaffold_context) { |&block| block.call }

    response = tool.call

    assert response.error?
    assert_equal true, response.to_h[:isError]
    assert_includes response.to_h.dig(:content, 0, :text), 'No record found for case_number'
  end

  def test_show_tool_reports_a_missing_id_to_mcp
    tool = build_show_tool_class.new(id: 99)
    tool.define_singleton_method(:do_show) { raise ActiveRecord::RecordNotFound }
    tool.define_singleton_method(:with_active_scaffold_context) { |&block| block.call }

    response = tool.call

    assert response.error?
    assert_equal true, response.to_h[:isError]
    assert_includes response.to_h.dig(:content, 0, :text), 'No record found for id 99'
  end

  def test_show_tool_applies_show_authorization
    tool = build_show_tool_class.new(id: 7)
    tool.define_singleton_method(:show_authorized?) { false }

    refute tool.send(:tool_authorized?)
  end

  def test_list_tool_generator_includes_shared_action_modules_after_list
    extension = Module.new do
      def list_authorized?
        false
      end

      def conditions_for_collection
        {account_id: current_user.account_id}
      end
    end
    tool_class = build_list_tool_class(modules: [extension])
    tool = tool_class.new

    refute tool.send(:list_authorized?)
    refute tool.send(:tool_authorized?)
    assert_operator tool_class.ancestors.index(extension), :<,
                    tool_class.ancestors.index(ActiveScaffold::Actions::List)
  end

  def test_list_tool_generator_includes_config_list_and_uses_its_list_columns
    config_list_module = Module.new do
      def list_columns
        [params[:config_list_view] || :config_list_column]
      end

      def set_default_sorting
        @set_default_sorting_called = true
        @list_view_default_sorting_applied = true if params[:sort].blank?
      end
    end
    ActiveScaffold::Actions.const_set(:ConfigList, config_list_module)
    list_view_security = Module.new do
      def compact_view_authorized?
        current_user.equal?(ActionMCP::Current.user) && params[:config_list_view] == 'Compact'
      end
    end

    tool_class = build_list_tool_class(
      config_list_action: true,
      named_views: %w[Compact Billing],
      named_view_security_methods: {'Compact' => :compact_view_authorized?},
      modules: [list_view_security]
    )

    assert_includes tool_class.ancestors, config_list_module
    assert_operator tool_class.ancestors.index(config_list_module), :<,
                    tool_class.ancestors.index(ActiveScaffold::Actions::List)
    assert_equal [:config_list_column], tool_class.new.send(:mcp_default_output_columns)
    assert_includes tool_class._schema_properties.keys, 'list_view'
    assert_includes tool_class._schema_properties.dig('list_view', :description),
                    'Configured views: `Compact` and `Billing`'
    assert_equal %w[Compact Billing], tool_class._schema_properties.dig('list_view', :enum)

    saved_view_tools = build_list_tool_class(
      config_list_action: true,
      named_views: ['Compact'],
      saved_list_views: true,
      sortable_columns: [:id]
    )
    assert_equal 2, saved_view_tools.size
    saved_views_tool_class, list_views_tool_class = saved_view_tools
    assert_includes saved_views_tool_class._schema_properties.keys, 'list_view'
    assert_nil saved_views_tool_class._schema_properties.dig('list_view', :enum)
    assert_includes saved_views_tool_class.description,
                    'Call `list_widgets_views` to get all views available to the current user'
    assert_equal 'list_widgets_views', list_views_tool_class.tool_name
    assert_equal 'List views for Widgets', list_views_tool_class.title

    fixed_columns_tool_class = build_list_tool_class(
      config_list_action: true,
      named_views: ['Compact'],
      columns: [:id]
    )
    assert_includes fixed_columns_tool_class._schema_properties.keys, 'list_view'
    assert_equal [:id], fixed_columns_tool_class.new.send(:mcp_configured_output_column_names)
    assert_nil fixed_columns_tool_class.new(list_view: 'Compact').send(:mcp_configured_output_column_names)

    tool = tool_class.new(list_view: 'Compact')
    assert_equal 'Compact', tool.params[:config_list_view]
    assert_equal ['Compact'], tool.send(:mcp_default_output_columns)
    assert tool.send(:compact_view_authorized?)

    pager = Pager.new(0, 0)
    page = Struct.new(:number, :pager).new(1, pager)
    tool.define_singleton_method(:do_list) do
      @page = page
      @records = []
    end
    tool.define_singleton_method(:mcp_output_columns) { [] }
    tool.define_singleton_method(:render) { |text:| JSON.parse(text) }
    tool.perform
    assert tool.instance_variable_get(:@set_default_sorting_called)
    assert tool.instance_variable_get(:@list_view_default_sorting_applied)

    saved_view_with_sort = saved_views_tool_class.new(list_view: 'My saved view', sort: 'id', sort_direction: 'desc')
    saved_view_with_sort.define_singleton_method(:do_list) do
      @page = page
      @records = []
    end
    saved_view_with_sort.define_singleton_method(:mcp_output_columns) { [] }
    saved_view_with_sort.define_singleton_method(:render) { |text:| JSON.parse(text) }
    saved_view_with_sort.perform

    assert_equal 'My saved view', saved_view_with_sort.params[:config_list_view]
    assert_equal 'id', saved_view_with_sort.params[:sort]
    assert_equal 'desc', saved_view_with_sort.params[:sort_direction]
    refute saved_view_with_sort.instance_variable_get(:@list_view_default_sorting_applied)
    assert_equal 'widgets', saved_view_with_sort.send(:controller_name)
    assert_equal 'as:widgets', saved_view_with_sort.send(:active_scaffold_session_storage_key)

    views_config = Struct.new(:named_views)
    active_config = Struct.new(:config_list).new(views_config.new(
                                                   [Struct.new(:name, :security_method, :tooltip).new('Compact', nil, 'Fewer columns')]
                                                 ))
    list_views_tool = list_views_tool_class.new
    list_views_tool.define_singleton_method(:active_scaffold_config) { active_config }
    list_views_tool.define_singleton_method(:config_list_named_views) do
      [['My saved view', 'my-saved-view'], 'Personal', %w[Compact Compact]]
    end
    rendered_views = nil
    list_views_tool.define_singleton_method(:render) { |text:| rendered_views = JSON.parse(text) }

    list_views_tool.perform

    assert_equal(
      [
        {'label' => 'Compact', 'value' => 'Compact', 'source' => 'configured', 'description' => 'Fewer columns'},
        {'label' => 'My saved view', 'value' => 'my-saved-view', 'source' => 'saved'},
        {'label' => 'Personal', 'value' => 'Personal', 'source' => 'saved'}
      ],
      rendered_views.fetch('views')
    )
  ensure
    if defined?(config_list_module) && ActiveScaffold::Actions.const_defined?(:ConfigList, false) &&
       ActiveScaffold::Actions.const_get(:ConfigList, false).equal?(config_list_module)
      ActiveScaffold::Actions.send(:remove_const, :ConfigList)
    end
  end

  def test_list_tool_generator_uses_configured_name_and_label
    tool_class = build_list_tool_class(name: 'list_tickets', label: 'Support tickets')

    assert_equal 'list_tickets', tool_class.tool_name
    assert_equal 'List Support tickets', tool_class.title
    assert_equal 'List Support tickets as a paginated collection. Use limit and page for pagination.', tool_class.description
    assert_equal 'List Support tickets', tool_class.to_h.dig(:annotations, 'title')
  end

  def test_list_tool_generator_uses_mcp_resource_name_and_label
    tool_class = build_list_tool_class(mcp_name: 'tickets', mcp_label: 'Support tickets')

    assert_equal 'list_tickets', tool_class.tool_name
    assert_equal 'List Support tickets', tool_class.title
  end

  def test_list_tool_description_summarizes_supported_filter_arguments
    tool_class = build_list_tool_class(filter_columns: {id: :equal})

    assert_equal(
      'List Widgets as a paginated collection. Supports column filters. Use limit and page for pagination.',
      tool_class.description
    )
  end

  def test_list_tool_generator_adds_search_when_active_scaffold_search_is_enabled
    tool_class = build_list_tool_class(search_action: true)

    assert_includes tool_class.ancestors, ActiveScaffold::Actions::Search
    assert_equal '%?%', tool_class.like_pattern(:full)
    assert_includes tool_class._schema_properties.keys, 'search'
    assert_equal(
      'Search text across Case number and Summary',
      tool_class._schema_properties.dig('search', :description)
    )
    assert_equal 'router', tool_class.new(search: 'router').params[:search]
    assert_includes tool_class.description, 'full-text search'
    assert_includes tool_class.description, 'Search text across Case number and Summary'
  end

  def test_list_tool_generator_adds_active_scaffold_sorting_for_non_output_virtual_columns
    tool_class = build_list_tool_class(
      columns: [:id],
      sortable_columns: %i[id priority],
      default_sorting: {priority: :desc, id: :asc}
    )

    assert_equal %w[id priority], tool_class._schema_properties.dig('sort', :enum)
    assert_equal %w[asc desc], tool_class._schema_properties.dig('sort_direction', :enum)
    assert_includes tool_class._schema_properties.dig('sort', :description),
                    'Allowed columns: `id` and `priority`'
    assert_includes tool_class._schema_properties.dig('sort', :description),
                    'When sort is omitted, the ActiveScaffold default sorting is `priority` DESC and `id` ASC'
    assert_includes tool_class.description, 'Supports sorting by `id` and `priority`'
    assert_includes tool_class.description,
                    'When sort is omitted, the ActiveScaffold default sorting is `priority` DESC and `id` ASC'

    default_direction = tool_class.new(sort: 'priority')
    assert_equal 'priority', default_direction.params[:sort]
    assert_equal 'asc', default_direction.params[:sort_direction]

    descending = tool_class.new(sort: 'id', sort_direction: 'desc')
    assert_equal 'id', descending.params[:sort]
    assert_equal 'desc', descending.params[:sort_direction]

    default_sorting = tool_class.new
    refute default_sorting.params.key?(:sort)
    refute default_sorting.params.key?(:sort_direction)
  end

  def test_list_tool_search_can_be_disabled_for_mcp
    tool_class = build_list_tool_class(search_action: true, search: false)

    refute_includes tool_class.ancestors, ActiveScaffold::Actions::Search
    refute_includes tool_class._schema_properties.keys, 'search'
  end

  def test_list_tool_prepares_search_before_listing_when_search_is_provided
    pager = Pager.new(0, 0)
    page = Struct.new(:number, :pager).new(1, pager)
    calls = []
    tool = build_list_tool_class(search_action: true).new(search: 'router')
    tool.define_singleton_method(:store_search_params_into_session) { calls << :store_search }
    tool.define_singleton_method(:do_search) { calls << :search }
    tool.define_singleton_method(:do_list) do
      calls << :list
      @page = page
      @records = []
    end
    tool.define_singleton_method(:mcp_output_columns) { [] }
    tool.define_singleton_method(:render) { |text:| JSON.parse(text) }

    tool.perform

    assert_equal %i[store_search search list], calls
  end

  def test_list_tool_provides_active_scaffold_session_storage_for_search
    tool = build_list_tool_class(search_action: true).new(search: 'router')
    config = Struct.new(:store_user_settings).new(true)
    tool.define_singleton_method(:active_scaffold_config) { config }
    tool.define_singleton_method(:session) { Object.new }

    tool.send(:store_search_params_into_session)

    assert_equal 'router', tool.send(:search_params)
    refute tool.params.key?(:search)
  end

  def test_list_tool_checks_search_authorization_only_for_a_search_call
    tool_class = build_list_tool_class(search_action: true)
    search_tool = tool_class.new(search: 'router')
    search_tool.define_singleton_method(:list_authorized?) { true }
    search_tool.define_singleton_method(:search_authorized?) { false }
    refute search_tool.send(:tool_authorized?)

    list_tool = tool_class.new
    list_tool.define_singleton_method(:list_authorized?) { true }
    list_tool.define_singleton_method(:search_authorized?) { flunk 'search authorization must not be checked' }
    assert list_tool.send(:tool_authorized?)
  end

  def test_list_tool_generator_uses_configured_description
    tool_class = build_list_tool_class(
      label: 'Tickets',
      description: 'Find support tickets using queue filters and pagination.'
    )

    assert_equal 'List Tickets', tool_class.title
    assert_equal 'Find support tickets using queue filters and pagination.', tool_class.description
  end

  def test_list_tool_returns_total_count_and_total_pages
    pager = Pager.new(57, 3)
    page = Struct.new(:number, :pager).new(2, pager)
    rendered = nil
    tool = build_list_tool_class.new
    tool.define_singleton_method(:do_list) do
      @page = page
      @records = []
    end
    tool.define_singleton_method(:mcp_output_columns) { [] }
    tool.define_singleton_method(:render) { |text:| rendered = JSON.parse(text) }

    tool.perform

    assert_equal [], rendered.fetch('records')
    assert_equal 2, rendered.fetch('page')
    assert_equal 57, rendered.fetch('total_count')
    assert_equal 3, rendered.fetch('total_pages')
  end

  def test_list_tool_allows_a_configured_module_to_override_result_rendering
    records = [Object.new]
    rendered_records = nil
    extension = Module.new do
      define_method(:render_result) { rendered_records = @records }
    end
    tool = build_list_tool_class(modules: [extension]).new
    tool.define_singleton_method(:do_list) { @records = records }
    tool.define_singleton_method(:render) { flunk 'default rendering must be replaceable' }

    tool.perform

    assert_same records, rendered_records
  end

  def test_list_tool_reports_requested_filters_disallowed_by_active_scaffold
    filter = ActiveScaffold::DataStructures::Filter.new(:filter, :select)
    filter.add(:all)
    used_filter = ActiveScaffold::DataStructures::Filter.new(:used_filter, :select)
    used_filter.add(:all)
    tool = build_list_tool_class(filters: :all, action_filters: [filter, used_filter]).new(
      filter: 'all',
      used_filter: 'all'
    )
    tool.define_singleton_method(:do_list) do
      @filter_states = {
        filter: {option: filter[:all], status: :applied, default: true, requested: true},
        used_filter: {option: used_filter[:all], status: :disallowed, default: true, requested: true}
      }
    end
    tool.define_singleton_method(:mcp_output_columns) { flunk 'disallowed results must not be serialized' }
    tool.define_singleton_method(:with_active_scaffold_context) { |&block| block.call }

    response = tool.call

    assert response.error?
    assert_equal true, response.to_h[:isError]
    assert_includes response.to_h.dig(:content, 0, :text), '`used_filter="all"`'
    assert_includes response.to_h.dig(:content, 0, :text), 'No records were returned'
    assert_includes response.to_h.dig(:content, 0, :text), 'only `used_filter` omitted'
    assert_includes response.to_h.dig(:content, 0, :text), 'keep all other arguments unchanged'
    assert_includes response.to_h.dig(:content, 0, :text), 'may be allowed with different arguments'
  end

  def test_list_tool_reports_default_filter_disallowed_by_active_scaffold
    filter = ActiveScaffold::DataStructures::Filter.new(:filter, :select)
    filter.add(:all)
    used_filter = ActiveScaffold::DataStructures::Filter.new(:used_filter, :select)
    used_filter.add(:used)
    tool = build_list_tool_class(filters: :all, action_filters: [filter, used_filter]).new(filter: 'all')
    pager = Pager.new(0, 0)
    page = Struct.new(:number, :pager).new(1, pager)
    rendered = nil
    tool.define_singleton_method(:do_list) do
      @filter_states = {
        filter: {option: filter[:all], status: :applied, default: true, requested: true},
        used_filter: {option: used_filter[:used], status: :disallowed, default: true, requested: false}
      }
      @page = page
      @records = []
    end
    tool.define_singleton_method(:mcp_output_columns) { [] }
    tool.define_singleton_method(:report_error) { |message| flunk "unexpected error: #{message}" }
    tool.define_singleton_method(:render) { |text:| rendered = JSON.parse(text) }

    tool.perform

    assert_equal [], rendered.fetch('records')
    assert_equal 0, rendered.fetch('total_count')
  end

  def test_list_tool_disables_controller_conditional_get_support
    tool = build_list_tool_class.new

    refute tool.send(:conditional_get_support?)
    refute_respond_to tool, :request
  end

  def test_list_tool_filters_class_and_record_authorized_output_columns
    tool_class = build_list_tool_class(columns: %i[id secret])
    model = Class.new do
      attr_accessor :id, :secret
    end
    model.define_singleton_method(:authorized_for?) { |options| options[:column] == :id }
    model.define_singleton_method(:primary_key) { :id }
    column_class = presenter_column_class(:name, :association)
    id_column = column_class.new(:id, nil)
    secret_column = column_class.new(:secret, nil)
    config = Struct.new(:model, :columns).new(model, {id: id_column, secret: secret_column})
    tool = tool_class.new
    tool.define_singleton_method(:active_scaffold_config) { config }

    assert_equal [id_column], tool.send(:mcp_output_columns)

    record = Struct.new(:id, :secret) do
      def authorized_for?(options)
        options[:column] == :id
      end

      def has_attribute?(name) # rubocop:disable Naming/PredicatePrefix
        %i[id secret].include?(name.to_sym)
      end
    end.new(1, 'private')
    assert_equal({id: 1}, tool.send(:mcp_record_hash, record, [id_column, secret_column]))
  end

  def test_output_columns_always_include_the_primary_key
    tool_class = build_list_tool_class(columns: %i[name])
    model = Class.new do
      attr_accessor :id, :name
    end
    model.define_singleton_method(:authorized_for?) { |_options| true }
    model.define_singleton_method(:primary_key) { :id }
    column_class = presenter_column_class(:name, :association)
    id_column = column_class.new(:id, nil)
    name_column = column_class.new(:name, nil)
    config = Struct.new(:model, :columns).new(model, {id: id_column, name: name_column})
    tool = tool_class.new
    tool.define_singleton_method(:active_scaffold_config) { config }

    assert_equal [id_column, name_column], tool.send(:mcp_output_columns)
  end

  def test_output_columns_omit_helper_only_virtual_columns_but_keep_nil_model_values
    column_class = presenter_column_class(:name, :association)
    virtual_column = column_class.new(:duration, nil)
    model_column = column_class.new(:finished_at, nil)
    model = Struct.new(:finished_at) do
      def authorized_for?(_options)
        true
      end
    end
    model.define_singleton_method(:authorized_for?) { |_options| true }
    model.define_singleton_method(:primary_key) { nil }
    columns = [virtual_column, model_column]
    config = Struct.new(:model, :columns).new(model, columns.index_by(&:name))
    tool = build_list_tool_class.new
    tool.define_singleton_method(:active_scaffold_config) { config }
    tool.define_singleton_method(:mcp_default_output_columns) { columns }
    output_columns = tool.send(:mcp_output_columns)

    assert_equal [model_column], output_columns
    assert_equal({finished_at: nil}, tool.send(:mcp_record_hash, model.new(nil), output_columns))
  end

  def test_output_columns_omit_model_methods_which_require_arguments
    column_class = presenter_column_class(:name, :association)
    columns = %i[required required_keyword optional splat].map { |name| column_class.new(name, nil) }
    model = Class.new do
      def required(value)
        value
      end

      def required_keyword(value:)
        value
      end

      def optional(value = 'optional')
        value
      end

      def splat(*values)
        values
      end
    end
    model.define_singleton_method(:authorized_for?) { |_options| true }
    model.define_singleton_method(:primary_key) { nil }
    config = Struct.new(:model, :columns).new(model, columns.index_by(&:name))
    tool = build_list_tool_class.new
    tool.define_singleton_method(:active_scaffold_config) { config }
    tool.define_singleton_method(:mcp_default_output_columns) { columns }

    assert_equal %i[optional splat], tool.send(:mcp_output_columns).map(&:name)
  end

  def test_output_columns_include_a_presenter_module_column_method
    extension = Module.new do
      def required_column(record, _column)
        record.required('overridden')
      end
    end
    column = presenter_column_class(:name, :association).new(:required, nil)
    model = Class.new do
      def authorized_for?(_options)
        true
      end

      def required(value)
        value
      end
    end
    model.define_singleton_method(:authorized_for?) { |_options| true }
    model.define_singleton_method(:primary_key) { nil }
    config = Struct.new(:model, :columns).new(model, {required: column})
    tool_class = build_list_tool_class(presenter_modules: [extension])
    tool = tool_class.new
    tool.define_singleton_method(:active_scaffold_config) { config }
    tool.define_singleton_method(:mcp_default_output_columns) { [column] }
    record = model.new

    assert_equal [column], tool.send(:mcp_output_columns)
    assert_equal({required: 'overridden'}, tool.send(:mcp_record_hash, record, [column]))
  end

  def test_presenter_module_can_present_list_columns_by_list_ui
    extension = Module.new do
      def mcp_list_badge(record, column, ui_options:)
        "#{ui_options.fetch(:prefix)}#{record.public_send(column.name)}"
      end
    end
    column_class = presenter_column_class(:name, :association, :list_ui, :list_ui_options, :options)
    column = column_class.new(:status, nil, :badge, {prefix: 'Status: '}, {})
    model = Struct.new(:status) do
      def authorized_for?(_options)
        true
      end
    end
    model.define_singleton_method(:authorized_for?) { |_options| true }
    model.define_singleton_method(:primary_key) { nil }
    config = Struct.new(:model, :columns).new(model, {status: column})
    tool = build_list_tool_class(presenter_modules: [extension]).new
    tool.define_singleton_method(:active_scaffold_config) { config }
    tool.define_singleton_method(:mcp_default_output_columns) { [column] }

    assert_equal [column], tool.send(:mcp_output_columns)
    assert_equal({status: 'Status: open'}, tool.send(:mcp_record_hash, model.new('open'), [column]))
  end

  def test_show_presenter_reuses_list_ui_method
    extension = Module.new do
      def mcp_list_badge(record, column, ui_options:)
        "#{ui_options.fetch(:prefix)}#{record.public_send(column.name)}"
      end
    end
    column_class = presenter_column_class(:name, :association, :show_ui, :show_ui_options, :options)
    column = column_class.new(:status, nil, :badge, {prefix: 'Status: '}, {})
    model = Struct.new(:status) do
      def authorized_for?(_options)
        true
      end
    end
    model.define_singleton_method(:authorized_for?) { |_options| true }
    model.define_singleton_method(:primary_key) { nil }
    config = Struct.new(:model, :columns).new(model, {status: column})
    tool = build_show_tool_class(presenter_modules: [extension]).new
    tool.define_singleton_method(:active_scaffold_config) { config }
    tool.define_singleton_method(:mcp_default_output_columns) { [column] }

    assert_equal [column], tool.send(:mcp_output_columns)
    assert_equal({status: 'Status: open'}, tool.send(:mcp_record_hash, model.new('open'), [column]))
  end

  def test_show_ui_method_takes_precedence_over_list_ui_method
    extension = Module.new do
      def mcp_list_badge(_record, _column, ui_options:)
        "list #{ui_options.inspect}"
      end

      def mcp_show_badge(_record, _column, ui_options:)
        "show #{ui_options.inspect}"
      end
    end
    column_class = presenter_column_class(:name, :association, :show_ui, :show_ui_options, :options)
    column = column_class.new(:status, nil, :badge, {}, {})
    model = Struct.new(:status) do
      def authorized_for?(_options)
        true
      end
    end
    model.define_singleton_method(:authorized_for?) { |_options| true }
    model.define_singleton_method(:primary_key) { nil }
    config = Struct.new(:model, :columns).new(model, {status: column})
    tool = build_show_tool_class(presenter_modules: [extension]).new
    tool.define_singleton_method(:active_scaffold_config) { config }
    tool.define_singleton_method(:mcp_default_output_columns) { [column] }

    assert_equal({status: 'show {}'}, tool.send(:mcp_record_hash, model.new('open'), [column]))
  end

  def test_presenter_returns_structured_metadata_for_active_scaffold_file_bridges
    blob_class = Struct.new(:filename, :content_type, :byte_size)
    active_storage_attachment = Struct.new(:blob).new(blob_class.new('logo.png', 'image/png', 123))
    active_storage_one = Struct.new(:attachment) do
      def attached? = true
    end.new(active_storage_attachment)
    active_storage_many = Struct.new(:attachments) do
      def attached? = true
    end.new([active_storage_attachment])
    paperclip = Data.define(:original_filename, :content_type, :size, :updated_at) do
      def file? = true
    end.new('contract.pdf', 'application/pdf', 456, Time.utc(2026, 1, 2, 3, 4, 5))
    carrierwave_file = Data.define(:filename, :content_type, :size).new('photo.jpg', 'image/jpeg', 789)
    carrierwave = Struct.new(:identifier, :file).new('photo.jpg', carrierwave_file)
    dragonfly = Data.define(:name, :mime_type, :size).new('scan.tif', 'image/tiff', 321)
    record = Struct.new(:one, :many, :paperclip, :carrierwave, :dragonfly).new(
      active_storage_one,
      active_storage_many,
      paperclip,
      carrierwave,
      dragonfly
    )
    presenter = build_list_tool_class.new.mcp_presenter
    column = Struct.new(:name).new

    column.name = :one
    assert_equal(
      {filename: 'logo.png', content_type: 'image/png', byte_size: 123},
      presenter.send(:mcp_list_active_storage_has_one, record, column, ui_options: {})
    )
    column.name = :many
    assert_equal(
      [{filename: 'logo.png', content_type: 'image/png', byte_size: 123}],
      presenter.send(:mcp_list_active_storage_has_many, record, column, ui_options: {})
    )
    column.name = :paperclip
    assert_equal(
      {
        filename: 'contract.pdf', content_type: 'application/pdf', byte_size: 456,
        updated_at: '2026-01-02T03:04:05Z'
      },
      presenter.send(:mcp_list_paperclip, record, column, ui_options: {})
    )
    column.name = :carrierwave
    assert_equal(
      {filename: 'photo.jpg', content_type: 'image/jpeg', byte_size: 789},
      presenter.send(:mcp_list_carrierwave, record, column, ui_options: {})
    )
    column.name = :dragonfly
    assert_equal(
      {filename: 'scan.tif', content_type: 'image/tiff', byte_size: 321},
      presenter.send(:mcp_list_dragonfly, record, column, ui_options: {})
    )
  end

  def test_presenter_caches_presentation_method_resolution_for_a_column
    ui_calls = 0
    extension = Module.new do
      def mcp_list_badge(record, column, ui_options:)
        record.public_send(column.name)
      end
    end
    column_class = presenter_column_class(:name, :association, :list_ui_options, :options)
    column = column_class.new(:status, nil, nil, {})
    column.define_singleton_method(:list_ui) do
      ui_calls += 1
      :badge
    end
    model = Struct.new(:status) do
      def authorized_for?(_options)
        true
      end
    end
    model.define_singleton_method(:authorized_for?) { |_options| true }
    model.define_singleton_method(:primary_key) { nil }
    config = Struct.new(:model, :columns).new(model, {status: column})
    tool = build_list_tool_class(presenter_modules: [extension]).new
    tool.define_singleton_method(:active_scaffold_config) { config }
    tool.define_singleton_method(:mcp_default_output_columns) { [column] }

    output_columns = tool.send(:mcp_output_columns)
    assert_equal({status: 'open'}, tool.send(:mcp_record_hash, model.new('open'), output_columns))
    assert_equal 1, ui_calls
  end

  def test_column_presenter_method_takes_precedence_over_show_ui
    extension = Module.new do
      def status_column(_record, _column)
        'column override'
      end

      def mcp_list_badge(_record, _column, ui_options:)
        "list UI #{ui_options.inspect}"
      end
    end
    column_class = presenter_column_class(:name, :association, :list_ui, :list_ui_options, :options)
    column = column_class.new(:status, nil, :badge, nil, {})
    model = Struct.new(:status) do
      def authorized_for?(_options)
        true
      end
    end
    model.define_singleton_method(:authorized_for?) { |_options| true }
    model.define_singleton_method(:primary_key) { nil }
    config = Struct.new(:model, :columns).new(model, {status: column})
    tool = build_list_tool_class(presenter_modules: [extension]).new
    tool.define_singleton_method(:active_scaffold_config) { config }
    tool.define_singleton_method(:mcp_default_output_columns) { [column] }

    assert_equal({status: 'column override'}, tool.send(:mcp_record_hash, model.new('open'), [column]))
  end

  def test_presenter_does_not_dispatch_column_methods_to_active_scaffold_actions
    column = presenter_column_class(:name, :association).new(:parent, nil)
    model = Struct.new(:parent) do
      def authorized_for?(_options)
        true
      end
    end
    model.define_singleton_method(:authorized_for?) { |_options| true }
    model.define_singleton_method(:primary_key) { nil }
    config = Struct.new(:model, :columns).new(model, {parent: column})
    tool = build_list_tool_class.new
    tool.define_singleton_method(:active_scaffold_config) { config }
    tool.define_singleton_method(:mcp_default_output_columns) { [column] }

    assert tool.respond_to?(:parent_column, true)
    assert_equal({parent: 'Top level'}, tool.send(:mcp_record_hash, model.new('Top level'), [column]))
  end

  def test_tool_can_use_a_custom_presenter_class
    presenter_class = Class.new do
      attr_reader :tool

      def initialize(tool)
        @tool = tool
      end

      def presentable_column?(_column)
        true
      end

      def record(record, columns, counts = nil)
        {value: record, columns: columns, counts: counts}
      end
    end
    association = Struct.new(:primary_key).new(:account_id)
    column = presenter_column_class(:name, :association).new(:tags, association)
    model = Struct.new(:primary_key).new(nil)
    model.define_singleton_method(:authorized_for?) { |_options| true }
    config = Struct.new(:model, :columns).new(model, {tags: column})
    record = Struct.new(:account_id) do
      def authorized_for?(_options)
        true
      end
    end.new(1)
    tool = build_list_tool_class(presenter: presenter_class).new
    tool.define_singleton_method(:active_scaffold_config) { config }
    tool.define_singleton_method(:mcp_default_output_columns) { [column] }
    tool.define_singleton_method(:count_on_association_class?) { |_column| true }

    assert_instance_of presenter_class, tool.mcp_presenter
    assert_equal [column], tool.send(:mcp_output_columns)
    tool.instance_variable_set(:@counts, {tags: {1 => 2}})
    assert_equal(
      {value: record, columns: [column], counts: {tags: 2}},
      tool.send(:mcp_record_hash, record, [column])
    )
  end

  def test_presenter_modules_extend_a_configured_presenter_in_an_action_specific_subclass
    presenter_class = Class.new(ActiveScaffold::MCP::Presenter)
    extension = Module.new do
      def marker
        :extended
      end
    end
    first_tool_class = build_list_tool_class(presenter: presenter_class, presenter_modules: extension)
    second_tool_class = build_list_tool_class(presenter: presenter_class)

    assert_operator first_tool_class.mcp_presenter_class, :<, presenter_class
    assert_equal :extended, first_tool_class.new.mcp_presenter.marker
    assert_same presenter_class, second_tool_class.mcp_presenter_class
    refute_respond_to second_tool_class.new.mcp_presenter, :marker
  end

  def test_list_tool_serializes_singular_and_collection_associations_as_id_and_label
    association_class = Struct.new(:name, :collection?, :polymorphic?)
    column_class = presenter_column_class(:name, :association)
    singular_column = column_class.new(:customer, association_class.new(:customer, false, false))
    collection_column = column_class.new(:tags, association_class.new(:tags, true, false))
    collection_column.define_singleton_method(:associated_limit) { nil }
    collection_column.define_singleton_method(:associated_number?) { true }
    associated_record_class = Struct.new(:id, :label) do
      def to_label
        label
      end
    end
    customer = associated_record_class.new(7, 'Acme')
    tags = [associated_record_class.new(2, 'Important'), associated_record_class.new(3, 'Open')]
    record = Struct.new(:customer, :tags) do
      def authorized_for?(_options)
        true
      end
    end.new(customer, tags)
    tool = build_list_tool_class.new

    assert_equal(
      {
        customer: {id: 7, label: 'Acme'},
        tags: [{id: 2, label: 'Important'}, {id: 3, label: 'Open'}]
      },
      tool.send(:mcp_record_hash, record, [singular_column, collection_column])
    )
    assert_equal(
      {customer: nil, tags: []},
      tool.send(:mcp_record_hash, record.class.new(nil, []), [singular_column, collection_column])
    )
  end

  def test_collection_associations_honor_associated_limit_and_number
    association = Struct.new(:name, :collection?).new(:tags, true)
    column = presenter_column_class(:name, :association, :associated_limit, :associated_number?).new(
      :tags, association, 2, true
    )
    associated_record_class = Struct.new(:id, :label) do
      def to_label
        label
      end
    end
    tags = [
      associated_record_class.new(2, 'Important'),
      associated_record_class.new(3, 'Open'),
      associated_record_class.new(4, 'Customer visible')
    ]
    record = Struct.new(:id, :tags) do
      def authorized_for?(_options)
        true
      end
    end.new(1, tags)

    assert_equal(
      {
        tags: {
          first_records: [{id: 2, label: 'Important'}, {id: 3, label: 'Open'}],
          count: 3
        }
      },
      build_list_tool_class.new.send(:mcp_record_hash, record, [column])
    )
  end

  def test_collection_associations_can_return_only_the_cached_count
    association = Struct.new(:name, :collection?, :primary_key).new(:tags, true, :account_id)
    column = presenter_column_class(:name, :association, :associated_limit, :associated_number?).new(
      :tags, association, 0, true
    )
    record = Struct.new(:id, :account_id, :tags) do
      def authorized_for?(_options)
        true
      end
    end.new(1, 9, Object.new)
    tool = build_list_tool_class.new
    tool.instance_variable_set(:@counts, {tags: {9 => 37}})
    tool.define_singleton_method(:count_on_association_class?) { |_column| true }

    assert_equal({tags: 37}, tool.send(:mcp_record_hash, record, [column]))
  end

  def test_positive_associated_limit_does_not_load_the_whole_collection
    association = Struct.new(:name, :collection?).new(:tags, true)
    column = presenter_column_class(:name, :association, :associated_limit, :associated_number?).new(
      :tags, association, 2, false
    )
    associated_record = Struct.new(:id) do
      def to_label
        "Tag #{id}"
      end
    end
    limited_relation = Object.new
    limited_relation.define_singleton_method(:to_a) do
      [associated_record.new(1), associated_record.new(2), associated_record.new(3)]
    end
    collection = Object.new
    collection.define_singleton_method(:loaded?) { false }
    collection.define_singleton_method(:limit) do |limit|
      raise 'unexpected limit' unless limit == 3

      limited_relation
    end
    collection.define_singleton_method(:map) { raise 'the whole collection must not be loaded' }
    record = Struct.new(:tags) do
      def authorized_for?(_options)
        true
      end
    end.new(collection)

    assert_equal(
      {
        tags: {
          first_records: [{id: 1, label: 'Tag 1'}, {id: 2, label: 'Tag 2'}],
          count: '>2'
        }
      },
      build_list_tool_class.new.send(:mcp_record_hash, record, [column])
    )
  end

  def test_positive_associated_limit_reports_when_all_records_were_loaded_without_counting
    association = Struct.new(:name, :collection?).new(:tags, true)
    column = presenter_column_class(:name, :association, :associated_limit, :associated_number?).new(
      :tags, association, 3, false
    )
    associated_record = Struct.new(:id) do
      def to_label
        "Tag #{id}"
      end
    end
    record = Struct.new(:tags) do
      def authorized_for?(_options)
        true
      end
    end.new([associated_record.new(1), associated_record.new(2)])

    assert_equal(
      {
        tags: {
          records: [{id: 1, label: 'Tag 1'}, {id: 2, label: 'Tag 2'}],
          count: 2
        }
      },
      build_list_tool_class.new.send(:mcp_record_hash, record, [column])
    )
  end

  def test_polymorphic_singular_association_includes_its_model
    association = Struct.new(:name, :collection?, :polymorphic?).new(:record, false, true)
    column = presenter_column_class(:name, :association).new(:record, association)
    associated_record_class = Class.new do
      extend ActiveModel::Naming

      attr_reader :id

      def initialize(id)
        @id = id
      end

      def to_label
        'Router 7'
      end
    end
    associated_record_class.define_singleton_method(:name) { 'Router' }
    record = Struct.new(:record) do
      def authorized_for?(_options)
        true
      end
    end.new(associated_record_class.new(7))

    assert_equal(
      {record: {id: 7, label: 'Router 7', model: 'Router'}},
      build_list_tool_class.new.send(:mcp_record_hash, record, [column])
    )
  end

  def test_mcp_uses_tool_generator_interface
    calls = []
    generated_tool = Class.new
    generator = Object.new
    generator.define_singleton_method(:generate_tools_for) do |*args|
      calls << args
      [generated_tool]
    end
    previous_generator = ActiveScaffold::Config::MCP.tool_generator
    ActiveScaffold::Config::MCP.tool_generator = generator
    controller = Class.new
    config = Object.new

    ActiveScaffold::MCP.generate_tools_for(controller, config)

    assert_equal [[controller, config]], calls
    assert_includes ActiveScaffold::MCP.generated_tool_classes, generated_tool
  ensure
    ActiveScaffold::MCP.generated_tool_classes.delete(generated_tool) if generated_tool
    ActiveScaffold::Config::MCP.tool_generator = previous_generator
  end

  def test_mcp_tracks_named_controllers_for_reload
    controller = Class.new
    Object.const_set(:MCPTrackedWidgetsController, controller)
    generator = Object.new
    generator.define_singleton_method(:generate_tools_for) { |_controller, _config| [] }
    previous_generator = ActiveScaffold::Config::MCP.tool_generator
    ActiveScaffold::Config::MCP.tool_generator = generator

    ActiveScaffold::MCP.generate_tools_for(controller, Object.new)

    assert_includes ActiveScaffold::MCP.generated_controller_names, 'MCPTrackedWidgetsController'
  ensure
    ActiveScaffold::MCP.generated_controller_names.delete('MCPTrackedWidgetsController')
    ActiveScaffold::Config::MCP.tool_generator = previous_generator
    Object.send(:remove_const, :MCPTrackedWidgetsController) if Object.const_defined?(:MCPTrackedWidgetsController, false)
  end

  def test_mcp_reload_replaces_generated_tools_using_current_controller
    original_tools = ActionMCP::ToolsRegistry.items.dup
    stale_tool = Class.new(ActiveScaffold::MCP::Tool)
    manual_tool = Class.new(ActionMCP::Tool) do
      tool_name 'manual_reload_test'
    end
    manual_active_scaffold_tool = Class.new(ActiveScaffold::MCP::Tool) do
      tool_name 'manual_active_scaffold_reload_test'
    end
    ActionMCP::ToolsRegistry.clear!
    ActionMCP::ToolsRegistry.register(manual_tool)
    ActionMCP::ToolsRegistry.register(manual_active_scaffold_tool)
    ActionMCP::ToolsRegistry.items['stale'] = stale_tool
    ActiveScaffold::MCP.generated_tool_classes << stale_tool
    ActiveScaffold::MCP.generated_controller_names << 'MCPReloadedWidgetsController'

    action_config = Object.new
    active_scaffold_config = Struct.new(:mcp).new(action_config)
    current_controller = Class.new
    current_controller.define_singleton_method(:active_scaffold_config) { active_scaffold_config }
    Object.const_set(:MCPReloadedWidgetsController, current_controller)
    calls = []
    generator = Object.new
    generator.define_singleton_method(:generate_tools_for) do |*arguments|
      calls << arguments
      []
    end
    previous_generator = ActiveScaffold::Config::MCP.tool_generator
    ActiveScaffold::Config::MCP.tool_generator = generator

    ActiveScaffold::MCP.reload_generated_tools!

    assert_equal [[current_controller, action_config]], calls
    assert_same manual_tool, ActionMCP::ToolsRegistry.items['manual_reload_test']
    assert_same manual_active_scaffold_tool, ActionMCP::ToolsRegistry.items['manual_active_scaffold_reload_test']
    refute ActionMCP::ToolsRegistry.items.key?('stale')
  ensure
    ActiveScaffold::MCP.generated_controller_names.delete('MCPReloadedWidgetsController')
    ActiveScaffold::MCP.generated_tool_classes.delete(stale_tool) if stale_tool
    ActiveScaffold::Config::MCP.tool_generator = previous_generator
    ActionMCP::ToolsRegistry.clear!
    original_tools&.each_value { |tool_class| ActionMCP::ToolsRegistry.register(tool_class) }
    Object.send(:remove_const, :MCPReloadedWidgetsController) if Object.const_defined?(:MCPReloadedWidgetsController, false)
  end

  def test_configured_base_tool_is_resolved_from_a_class_name_or_callable
    previous_base = ActiveScaffold::Config::MCP.base_tool
    ActiveScaffold::Config::MCP.base_tool = 'ActionMCP::Tool'
    assert_same ActionMCP::Tool, ActiveScaffold::Config::MCP.resolve_tool(:base)

    custom_base = Class.new(ActionMCP::Tool)
    ActiveScaffold::Config::MCP.base_tool = -> { custom_base }
    assert_same custom_base, ActiveScaffold::Config::MCP.resolve_tool(:base)
  ensure
    ActiveScaffold::Config::MCP.base_tool = previous_base
  end

  def test_base_tool_rejects_an_unauthorized_call_before_perform
    tool_class = Class.new(ActiveScaffold::MCP::Tool) do
      self.mcp_action_name = :update
      tool_name 'unauthorized_active_scaffold_tool'

      def self.active_scaffold_tool_authorized?(**)
        false
      end

      def perform
        raise 'perform must not be called'
      end
    end

    response = tool_class.new.call

    assert response.error?
    assert_includes response.to_h.dig(:content, 0, :text), 'update action is not allowed'
  end

  def test_base_tool_builds_user_config_with_active_scaffold_params
    user_config = Object.new
    calls = []
    config = Object.new
    config.define_singleton_method(:new_user_settings) { |session, params| calls << [session, params] }
    config.define_singleton_method(:user) { user_config }
    tool_class = Class.new(ActiveScaffold::MCP::Tool)
    tool_class.active_scaffold_config = config
    tool = tool_class.new

    assert_same user_config, tool.active_scaffold_config
    assert_equal 1, calls.length
    assert_equal({}, calls.first.first)
    assert_equal 'json', calls.first.last[:format]
    assert_same user_config, tool.active_scaffold_config
    assert_equal 1, calls.length
  end

  def test_base_tool_serializes_associated_records
    model_name = Struct.new(:human).new('Company')
    record_class = Class.new do
      define_singleton_method(:model_name) { model_name }
    end
    record = record_class.new
    record.define_singleton_method(:id) { 12 }
    record.define_singleton_method(:to_label) { 'Acme' }
    tool = Class.new(ActiveScaffold::MCP::Tool).new

    assert_equal({id: 12, label: 'Acme'}, tool.send(:mcp_associated_record_hash, record))
    assert_equal(
      {id: 12, label: 'Acme', model: 'Company'},
      tool.send(:mcp_associated_record_hash, record, polymorphic: true)
    )
  end

  def test_base_tool_processes_member_and_collection_action_links
    action_link = Object.new
    action_links = ActiveSupport::HashWithIndifferentAccess.new(archive: action_link)
    config = Struct.new(:action_links).new(action_links)
    tool_class = Class.new(ActiveScaffold::MCP::Tool)
    tool_class.mcp_action_name = :archive

    member_tool = tool_class.new
    member_tool.define_singleton_method(:active_scaffold_config) { config }
    member_tool.instance_variable_set(:@params, ActionController::Parameters.new(id: 7))
    record = Object.new
    member_tool.define_singleton_method(:get_row) { |_security_options| @record = record }
    yielded_record = nil
    member_tool.send(:process_action_link_action) { |value| yielded_record = value }
    assert_same record, yielded_record

    missing_tool = tool_class.new
    missing_tool.define_singleton_method(:active_scaffold_config) { config }
    missing_tool.instance_variable_set(:@params, ActionController::Parameters.new(id: 8))
    missing_tool.define_singleton_method(:get_row) { |_security_options| @record = nil }
    missing_tool.send(:process_action_link_action) { flunk 'an unavailable record must not be yielded' }
    refute missing_tool.send(:successful?)
    assert_equal ['Record is not available for archive'], missing_tool.flash.messages

    collection_tool = tool_class.new
    collection_tool.define_singleton_method(:active_scaffold_config) { config }
    collection_tool.define_singleton_method(:action_link_authorized?) { |link| link.equal?(action_link) }
    yielded = false
    collection_tool.send(:process_action_link_action) { yielded = true }
    assert yielded

    denied_tool = tool_class.new
    denied_tool.define_singleton_method(:active_scaffold_config) { config }
    denied_tool.define_singleton_method(:action_link_authorized?) { |_link| false }
    assert_raises(ActiveScaffold::ActionNotAllowed) do
      denied_tool.send(:process_action_link_action) { flunk 'an unauthorized action must not be yielded' }
    end
  end

  def test_list_tool_generator_supports_all_filter_operator_params
    cases = {
      not_equal: [{id_not: 7}, 'id!', 7],
      not_in: [{id_not_in: [7, 8]}, 'id!', [7, 8]],
      not_between: [{id_not_from: 3, id_not_to: 9}, 'id!', '3..9'],
      null: [{id_null: true}, 'id', ''],
      not_null: [{id_not_null: true}, 'id!', '']
    }

    cases.each do |operator, (arguments, param_name, expected)|
      tool_class = build_list_tool_class(filter_columns: {id: operator})

      assert_equal expected, tool_class.new(arguments).params[param_name], operator.to_s
    end
  end

  def test_list_tool_generator_supports_filter_column_shorthand_and_sets
    tool_class = build_list_tool_class_with_columns(
      {id: :integer, due_on: :date, created_at: :datetime},
      filter_columns: [:id],
      filter_column_sets: {dates: :equal, timestamps: :between}
    )

    assert_includes tool_class._schema_properties.keys, 'id'
    assert_includes tool_class._schema_properties.keys, 'due_on'
    assert_includes tool_class._schema_properties.keys, 'created_at_from'
    assert_includes tool_class._schema_properties.keys, 'created_at_to'
    assert_equal '2026-11-16', tool_class.new(due_on: '2026-11-16').params[:due_on]
  end

  def test_list_tool_generator_rejects_unknown_filter_sets_and_operators
    error = assert_raises(ArgumentError) do
      build_list_tool_class(filter_column_sets: {amounts: :equal})
    end
    assert_includes error.message, 'unknown MCP filter column set: amounts'

    error = assert_raises(ArgumentError) do
      build_list_tool_class(filter_columns: {id: :contains})
    end
    assert_includes error.message, 'unsupported MCP filter operator for id: contains'
  end

  def test_mcp_config_normalizes_edge_case_action_declarations
    assert_equal({}, ActiveScaffold::Config::MCP.normalize_operator_map(nil))
    assert_equal({}, ActiveScaffold::Config::MCP.normalize_filter_column_sets(nil))
    assert_equal 1, ActiveScaffold::Config::MCP.duplicate_setting(:limit, 1)

    error = assert_raises(ArgumentError) do
      ActiveScaffold::Config::MCP.expose(:list, :invalid)
    end
    assert_includes error.message, 'settings for list must be an array or hash'

    core = Struct.new(:model_id).new(:widgets)
    config = ActiveScaffold::Config::MCP.new(core)
    config.expose :list, filter_columns: [:id]
    config.expose(:list)

    assert_equal [:id], config.settings_for(:list)[:filter_columns]
    assert_nil config.settings_for(:show)
    assert_nil config.setting_for(:show, :columns)
    assert_raises(NoMethodError) { config.missing_mcp_action }
    assert_raises(NoMethodError) { ActiveScaffold::Config::MCP.missing_mcp_action }
  end

  def test_global_mcp_expose_preserves_existing_settings_without_a_block
    with_mcp_defaults do |global|
      global.expose :list, columns: [:id]
      action_config = global.expose(:list)

      assert_instance_of ActiveScaffold::MCP::ActionConfig, action_config
      assert_equal [:id], action_config.columns
    end
  end

  def test_mcp_config_accepts_a_validator_instance
    previous_validator = ActiveScaffold::Config::MCP.settings_validator
    validator = Object.new
    calls = []
    validator.define_singleton_method(:validate!) do |action_name, settings|
      calls << [action_name, settings]
      settings
    end
    ActiveScaffold::Config::MCP.settings_validator = validator

    ActiveScaffold::Config::MCP.validate_setting!(:publish, :description, 'Publish a widget')

    assert_equal [[:publish, {description: 'Publish a widget'}]], calls
  ensure
    ActiveScaffold::Config::MCP.settings_validator = previous_validator
  end

  def test_setting_for_resolves_the_registration_key_separately_from_action_defaults
    config = ActiveScaffold::Config::MCP.new(generator_factory_core(update: nil))
    config.update.optimistic_lock = :required
    assert_nil config.setting_for(:update, :optimistic_lock)
    config.expose :update, name: :dispatch, optimistic_lock: false
    assert_equal false, config.setting_for('dispatch', 'optimistic_lock')
    assert_equal :required, config.update.optimistic_lock
    assert_nil config.setting_for(:update, :optimistic_lock)

    config.update.description = 'Default'
    assert_equal 'Default', config.setting_for(:dispatch, :description)
  end

  def test_wildcard_defaults_are_cached_per_controller_and_passed_to_generators
    with_mcp_defaults do |global|
      global.expose :all, label: 'Widgets'
      global.list.columns = [:name]
      core = generator_factory_core(list: generator_factory_action_config(:read, [:name]))
      config = global.new(core)
      config.list.columns = [:id]
      factory = ActiveScaffold::MCP::GeneratorFactory.new
      generator = Object.new
      generator.define_singleton_method(:generate_tool_for) { |settings:, **| [settings] }
      factory.register(generator, actions: :list)

      settings = factory.generate_tools_for(Class.new, config).sole
      assert_same settings, config.settings_for(:list)
      assert_predicate settings, :frozen?
      assert_equal({label: 'Widgets', columns: [:id]}, settings)
      assert_same settings[:columns], config.setting_for('list', 'columns')
      assert_same settings[:columns], config.list.columns
      assert_raises(FrozenError) { config.filter_column_sets = {foreign_keys: :in} }
      assert_raises(FrozenError) { config.list.columns = [:name] }

      global.list.columns = [:status]
      assert_equal [:status], global.new(core).setting_for(:list, :columns)
      assert_equal [:id], config.setting_for(:list, :columns)
    end
  end

  def test_single_setting_reads_do_not_copy_unrelated_properties
    config = ActiveScaffold::Config::MCP.new(generator_factory_core(update: nil))
    copies = 0
    marker = Object.new
    marker.define_singleton_method(:deep_dup) do
      copies += 1
      self
    end
    config.update.properties = {name: {default: marker}}
    config.update.description = 'Edit'
    tool = config.expose :update, name: :dispatch, description: 'Dispatch', properties: {note: {default: marker}}
    copies = 0

    assert_equal 'Edit', config.update.description
    assert_equal 'Dispatch', tool.description
    assert_nil tool.modules
    assert_equal 0, copies
    assert_same marker, tool.properties.dig(:note, :default)
    assert_equal 1, copies
  end

  def test_single_settings_match_full_settings_and_preserve_mutation_isolation
    config = ActiveScaffold::Config::MCP.new(generator_factory_core(list: nil))
    config.filter_column_sets = {foreign_keys: :in}
    config.expose :all, label: 'All', search: true
    extension = Module.new
    presenter = Class.new
    config.list.modules = extension
    config.list.description = 'Default'
    tool = config.expose :list, name: :tickets, presenter:, search: false, filter_columns: {id: [:equal]}
    settings = config.settings_for(:tickets)
    settings.each { |key, value| assert_equal value, tool[key.to_s] }
    assert_same presenter, tool.presenter
    assert_same extension, tool.modules.first
    tool.modules.clear
    tool.description << ' changed'
    tool.filter_columns[:id] << :in
    assert_equal settings, config.settings_for(:tickets)

    config.list.description = 'Changed'
    assert_equal 'Changed', tool.description
    tool.description = 'Override'
    assert_equal 'Override', tool.description
    assert_equal 'Changed', config.list.description
  end

  def test_action_config_delegates_only_attribute_style_calls
    owner = Object.new
    owner.define_singleton_method(:default_setting_for) { |_action, setting| setting }
    action_config = ActiveScaffold::MCP::ActionConfig.new(owner, :list)

    assert_equal :columns, action_config.columns
    assert_raises(NoMethodError) { action_config.columns(:unexpected) }
  end

  def test_generator_factory_reports_missing_generators_and_exposes_all_actions
    core = generator_factory_core(
      list: generator_factory_action_config(:read, []),
      update: generator_factory_action_config(:update, [])
    )
    mcp_config = generator_factory_mcp_config(core, all: {})
    factory = ActiveScaffold::MCP::GeneratorFactory.new
    factory.register(generator_returning(:list_tool), actions: :list)
    factory.register(generator_returning(:update_tool), actions: :update)

    assert_equal %i[list_tool update_tool], factory.generate_tools_for(Class.new, mcp_config)

    missing_factory = ActiveScaffold::MCP::GeneratorFactory.new
    missing_core = generator_factory_core(publish: generator_factory_action_config(:update, []))
    missing_config = generator_factory_mcp_config(missing_core, publish: {})
    error = assert_raises(ActiveScaffold::MCP::GeneratorFactory::GeneratorNotFound) do
      missing_factory.generate_tools_for(Class.new, missing_config)
    end
    assert_includes error.message, '#publish'
  end

  def test_generator_factory_handles_sparse_and_named_custom_action_configs
    names_collection = Object.new
    names_collection.define_singleton_method(:names) { [:publish] }
    names_collection.define_singleton_method(:[]) { |_name| Object.new }
    sparse_core = generator_factory_core({}, custom_actions: names_collection)
    sparse_config = generator_factory_mcp_config(sparse_core, publish: {})
    factory = ActiveScaffold::MCP::GeneratorFactory.new
    factory.register_custom(generator_returning(:publish_tool))

    assert_equal [:publish_tool], factory.generate_tools_for(Class.new, sparse_config)

    empty_core = generator_factory_core({}, custom_actions: Object.new)
    empty_config = generator_factory_mcp_config(empty_core, publish: {})

    assert_empty factory.generate_tools_for(Class.new, empty_config)
  end

  def test_show_tool_generator_rejects_invalid_identifiers_and_supports_list
    error = assert_raises(ArgumentError) do
      build_show_tool_class({}, primary_key: nil)
    end
    assert_includes error.message, 'without a primary key'

    error = assert_raises(ArgumentError) do
      build_show_tool_class({}, primary_key: %w[tenant_id id])
    end
    assert_includes error.message, 'composite primary keys'

    error = assert_raises(ArgumentError) do
      build_show_tool_class(lookup_columns: [:missing])
    end
    assert_includes error.message, 'unknown show lookup columns: missing'

    tool_class = build_show_tool_class({}, actions: %i[list show])
    assert_includes tool_class.ancestors, ActiveScaffold::Actions::List
  end

  def test_tool_generator_maps_all_json_schema_types_and_formats
    column = Struct.new(:type)
    generator = ActiveScaffold::MCP::ToolGenerator

    assert_equal 'number', generator.send(:json_type, column.new(:decimal))
    assert_equal 'number', generator.send(:json_type, column.new(:float))
    assert_equal 'string', generator.send(:json_type, nil)
    assert_equal 'date', generator.send(:json_format, column.new(:date))
    assert_nil generator.send(:json_format, column.new(:string))
    assert_nil generator.send(:json_format, nil)
  end

  def test_false_null_filters_and_unknown_mappings_are_ignored
    null_tool = build_list_tool_class(filter_columns: {id: :null}).new(id_null: false)
    not_null_tool = build_list_tool_class(filter_columns: {id: :not_null}).new(id_not_null: false)

    refute null_tool.params.key?(:id)
    refute not_null_tool.params.key?('id!')

    tool_class = Class.new(ActiveScaffold::MCP::Tool)
    tool_class.property :unused, type: 'string'
    tool_class.mcp_param_mappings = {unused: {target: :id, operator: :unsupported}}
    tool = tool_class.new(unused: 'value')

    assert_equal 'json', tool.params[:format]
    refute tool.params.key?(:id)
  end

  def test_profile_user_rejects_a_class_without_find
    Object.const_set(:MCPUserWithoutFind, Class.new)

    error = assert_raises(ActiveScaffold::MCP::ProfileUser::InvalidReference) do
      ActiveScaffold::MCP::ProfileUser.resolve('MCPUserWithoutFind#1')
    end
    assert_includes error.message, 'class must respond to find'
  ensure
    Object.send(:remove_const, :MCPUserWithoutFind) if Object.const_defined?(:MCPUserWithoutFind, false)
  end

  def test_mcp_returns_no_tools_when_generation_is_disabled
    previous_generator = ActiveScaffold::Config::MCP.tool_generator
    ActiveScaffold::Config::MCP.tool_generator = nil

    assert_empty ActiveScaffold::MCP.generate_tools_for(Class.new, Object.new)
  ensure
    ActiveScaffold::Config::MCP.tool_generator = previous_generator
  end

  def test_engine_initializer_and_prepare_callback_handle_both_states
    previous_defaults = ActiveScaffold.method(:defaults)
    previous_application = Rails.application
    previous_reload = ActiveScaffold::MCP.method(:reload_generated_tools!)
    initializer = ActiveScaffold::MCP::Engine.initializers.find do |candidate|
      candidate.name == 'active_scaffold_mcp.initialize'
    end

    [[], [:mcp]].each do |initial_actions|
      config = Struct.new(:actions).new(initial_actions.dup)
      ActiveScaffold.define_singleton_method(:defaults) { |&block| block.call(config) }
      initializer.run(nil)
      assert_equal [:mcp], config.actions
    end

    prepare_callback = ActiveScaffold::MCP::Engine.config.to_prepare_blocks.find do |callback|
      callback.source_location&.first&.end_with?('/active_scaffold/mcp/engine.rb')
    end
    reloads = 0
    [false, true].each do |reloading_enabled|
      application_config = Object.new
      application_config.define_singleton_method(:reloading_enabled?) { reloading_enabled }
      application = Struct.new(:config).new(application_config)
      Rails.define_singleton_method(:application) { application }
      ActiveScaffold::MCP.define_singleton_method(:reload_generated_tools!) { reloads += 1 }
      prepare_callback.call
    end
    assert_equal 1, reloads
  ensure
    ActiveScaffold.define_singleton_method(:defaults, previous_defaults) if previous_defaults
    Rails.define_singleton_method(:application) { previous_application }
    ActiveScaffold::MCP.define_singleton_method(:reload_generated_tools!, previous_reload) if previous_reload
  end

  def test_list_generator_edge_case_descriptions_and_defaults
    created_config_list = !ActiveScaffold::Actions.const_defined?(:ConfigList, false)
    ActiveScaffold::Actions.const_set(:ConfigList, Module.new) if created_config_list

    missing_column_tool = build_list_tool_class(filter_columns: {missing: :equal})
    refute_includes missing_column_tool._schema_properties.keys, 'missing'

    empty_search_tool = build_list_tool_class(search_action: true, configured_search_columns: [])
    assert_equal(
      'Search text across the configured ActiveScaffold search columns',
      empty_search_tool._schema_properties.dig('search', :description)
    )

    many_search_columns = Array.new(13) { |index| [:"field_#{index}", nil] }
    many_search_tool = build_list_tool_class(
      search_action: true,
      configured_search_columns: many_search_columns
    )
    assert_includes many_search_tool._schema_properties.dig('search', :description), 'and 1 more'

    no_views_tool = build_list_tool_class(config_list_action: true, named_views: [])
    refute_includes no_views_tool._schema_properties.keys, 'list_view'

    saved_view_tools = build_list_tool_class(config_list_action: true, named_views: [], saved_list_views: true)
    assert_equal 2, saved_view_tools.length
    assert_includes saved_view_tools.first._schema_properties.keys, 'list_view'
    refute_includes saved_view_tools.first.description, 'Configured views:'

    default_limit_tool = build_list_tool_class(
      per_page: 0,
      action_config_without_sorting: true,
      sortable_columns: [:id]
    )
    assert_equal 25, default_limit_tool.new.limit
    assert_includes default_limit_tool.description, 'configured ActiveScaffold default sorting is used'
  ensure
    ActiveScaffold::Actions.send(:remove_const, :ConfigList) if created_config_list
  end

  def test_list_views_omit_denied_views_and_blank_tooltips
    view = Struct.new(:name, :security_method, :tooltip)
    views = [
      view.new('Denied', :denied_view?, 'Hidden'),
      view.new('Visible', nil, nil)
    ]
    active_config = Struct.new(:config_list).new(Struct.new(:named_views).new(views))
    tool = Class.new(ActiveScaffold::MCP::ListViewsTool).new
    tool.define_singleton_method(:active_scaffold_config) { active_config }
    tool.define_singleton_method(:denied_view?) { false }
    tool.define_singleton_method(:config_list_named_views) { [] }

    assert_equal(
      [{label: 'Visible', value: 'Visible', source: 'configured'}],
      tool.send(:mcp_available_list_views)
    )
  end

  def test_presenter_handles_unloaded_counts_loaded_collections_and_zero_limits
    presenter = build_list_tool_class.new.mcp_presenter
    association = Struct.new(:name, :collection?).new(:tags, true)
    zero_column = presenter_column_class(:name, :association, :associated_limit, :associated_number?).new(
      :tags, association, 0, false
    )
    record = Struct.new(:tags).new([])

    assert_nil presenter.send(:collection_association_value, record, [], zero_column, nil)

    loaded_collection = Object.new
    loaded_collection.define_singleton_method(:loaded?) { true }
    loaded_collection.define_singleton_method(:first) { |limit| %i[first second third].first(limit) }
    assert_equal %i[first second], presenter.send(:limited_associated_records, loaded_collection, 2)

    numbered_column = Struct.new(:name).new(:tags)
    assert_equal 3, presenter.send(:association_size, record, %i[a b c], numbered_column, nil)
  end

  def test_list_tool_reports_a_disallowed_raw_filter_and_uses_default_action_error
    tool_class = build_list_tool_class
    tool_class.mcp_action_name = :list
    tool = tool_class.new
    tool.instance_variable_set(:@params, ActionController::Parameters.new(status: 'closed'))
    tool.instance_variable_set(
      :@filter_states,
      {status: {option: nil, status: :disallowed, requested: true}}
    )
    reported_error = nil
    tool.define_singleton_method(:report_error) { |message| reported_error = message }

    assert tool.send(:report_disallowed_filters)
    assert_includes reported_error, '`status="closed"`'
    assert_includes tool.send(:action_not_allowed_message), 'list action is not allowed'
  end

  def test_tool_fallback_paths_handle_nil_attributes_and_missing_application
    previous_application = Rails.application
    previous_filters = ActiveScaffold::MCP::Tool.instance_variable_get(:@parameter_filter_filters)
    previous_filter = ActiveScaffold::MCP::Tool.instance_variable_get(:@parameter_filter)
    ActiveScaffold::MCP::Tool.instance_variable_set(:@parameter_filter_filters, [:force_refresh])

    Rails.define_singleton_method(:application) { nil }
    assert_instance_of ActiveSupport::ParameterFilter, ActiveScaffold::MCP::Tool.parameter_filter

    tool = Class.new(ActiveScaffold::MCP::Tool).new(nil)
    assert_equal [], tool.instance_variable_get(:@provided_mcp_arguments)
  ensure
    Rails.define_singleton_method(:application) { previous_application }
    ActiveScaffold::MCP::Tool.instance_variable_set(:@parameter_filter_filters, previous_filters)
    ActiveScaffold::MCP::Tool.instance_variable_set(:@parameter_filter, previous_filter)
  end

  def test_tool_logs_without_a_notifier_or_wire_arguments
    previous_logger = Rails.logger
    logged = []
    logger = Object.new
    logger.define_singleton_method(:error) { |message| logged << message }
    tool_class = Class.new(ActiveScaffold::MCP::Tool) do
      tool_name 'fallback_exception_arguments'
    end
    tool = tool_class.new(case_number: 'S0000008')
    exception = RuntimeError.new('fallback failure')
    exception.set_backtrace(["tool.rb:1:in 'perform'"])
    Rails.logger = logger

    tool.send(:report_active_scaffold_exception, exception)

    assert_includes logged.join, 'fallback_exception_arguments failed'
    assert_includes logged.join, 'S0000008'
  ensure
    Rails.logger = previous_logger
  end

  def test_primary_key_columns_honor_model_authorization
    model = Struct.new(:primary_key).new('id')
    model.define_singleton_method(:authorized_for?) { |**| false }
    config = Struct.new(:model, :columns).new(model, {'id' => Object.new})
    tool = Class.new(ActiveScaffold::MCP::Tool).new
    tool.define_singleton_method(:active_scaffold_config) { config }

    assert_empty tool.send(:mcp_primary_key_columns)
  end

  def test_generator_factory_applies_a_default_rule_without_crud_type
    action_config = Struct.new(:columns).new([])
    core = generator_factory_core(details: action_config)
    mcp_config = generator_factory_mcp_config(core, details: {})
    factory = ActiveScaffold::MCP::GeneratorFactory.new
    factory.register_default(generator_returning(:details_tool))

    assert_equal [:details_tool], factory.generate_tools_for(Class.new, mcp_config)
  end

  def test_list_filter_generation_handles_partial_polymorphic_columns_and_filter_subsets
    reflection = Struct.new(:foreign_key, :foreign_type) do
      def polymorphic?
        true
      end
    end.new('record_id', 'record_type')
    model = Object.new
    model.define_singleton_method(:reflect_on_all_associations) { |_macro| [reflection] }
    column = Struct.new(:name, :type)

    core_without_key_filter = Struct.new(:model, :_columns_hash).new(
      model,
      {'record_id' => column.new('record_id', :integer), 'record_type' => column.new('record_type', :string)}
    )
    assert_equal(
      {id: :equal},
      ActiveScaffold::MCP::ListToolGenerator.send(
        :configured_filter_columns,
        core_without_key_filter,
        {filter_columns: {id: :equal}}
      )
    )

    core_without_type_column = Struct.new(:model, :_columns_hash).new(
      model,
      {'record_id' => column.new('record_id', :integer)}
    )
    assert_equal(
      {record_id: :equal},
      ActiveScaffold::MCP::ListToolGenerator.send(
        :configured_filter_columns,
        core_without_type_column,
        {filter_columns: {record_id: :equal}}
      )
    )

    filter = ActiveScaffold::DataStructures::Filter.new(:status, :select)
    filters = Object.new
    filters.define_singleton_method(:[]) { |name| name.to_sym == :status ? filter : nil }
    filters.define_singleton_method(:to_a) { [filter] }
    tool_class = build_list_tool_class(filters: [:status], action_filters: filters)

    assert_includes tool_class._schema_properties.keys, 'status'
    assert_equal [], tool_class._schema_properties.dig('status', :enum)
  end

  def test_association_counts_default_to_the_record_primary_key
    association = Struct.new(:primary_key).new(:account_id)
    column = presenter_column_class(:name, :association).new(:tags, association)
    record = Struct.new(:id).new(7)
    tool = Class.new(ActiveScaffold::MCP::Tool).new
    tool.instance_variable_set(:@counts, {tags: {7 => 4}})
    tool.define_singleton_method(:count_on_association_class?) { |_column| false }

    assert_equal({tags: 4}, tool.send(:association_counts_for, record, [column]))
  end

  private

  def presenter_column_class(*members)
    Struct.new(*members) do
      define_method(:list_ui) { nil } unless method_defined?(:list_ui)
      define_method(:show_ui) { list_ui } unless method_defined?(:show_ui)
    end
  end

  def build_list_tool_class_with_columns(column_types, settings = {})
    database_column = Struct.new(:name, :type)
    columns = column_types.to_h do |name, type|
      [name.to_s, database_column.new(name.to_s, type)]
    end
    model_name = Struct.new(:route_key) do
      def human(count:)
        count == 2 ? 'Widgets' : 'Widget'
      end
    end.new('widgets')
    model = Struct.new(:model_name, :primary_key).new(model_name, 'id')
    active_scaffold_column = Struct.new(:name) do
      def sortable?
        false
      end
    end
    core = Struct.new(:model, :_columns_hash, :columns, :actions).new(
      model,
      columns,
      columns.keys.map { |name| active_scaffold_column.new(name) },
      [:list]
    )
    configure_active_record_core(core)
    action_config = Struct.new(:per_page, :filters, :sorting).new(20, [], nil)

    ActiveScaffold::MCP::ListToolGenerator.generate_tool_for(
      controller_class: Class.new,
      action_name: :list,
      action_config: action_config,
      mcp_config: list_mcp_config(core),
      settings: settings
    )
  end

  def build_list_tool_class(settings = {})
    settings = settings.dup
    mcp_name = settings.delete(:mcp_name)
    mcp_label = settings.delete(:mcp_label)
    action_filters = settings.delete(:action_filters) || []
    search_action = settings.delete(:search_action)
    config_list_action = settings.delete(:config_list_action)
    named_views = Array(settings.delete(:named_views))
    named_view_security_methods = settings.delete(:named_view_security_methods) || {}
    saved_list_views = settings.delete(:saved_list_views)
    per_page = settings.delete(:per_page)
    action_config_without_sorting = settings.delete(:action_config_without_sorting)
    configured_search_column_data = settings.delete(:configured_search_columns)
    controller_class = settings.delete(:controller_class) || Class.new
    unless controller_class.respond_to?(:controller_name)
      controller_class.define_singleton_method(:controller_name) { 'widgets' }
    end
    unless controller_class.respond_to?(:controller_path)
      controller_class.define_singleton_method(:controller_path) { 'widgets' }
    end
    sortable_column_names = Array(settings.delete(:sortable_columns)).map(&:to_s)
    default_sorting = settings.delete(:default_sorting)
    database_column = Struct.new(:name, :type).new('id', :integer)
    active_scaffold_column_class = Struct.new(:name, :sortable) do
      def sortable?
        sortable
      end
    end
    active_scaffold_columns = (['id'] + sortable_column_names).uniq.map do |name|
      active_scaffold_column_class.new(name, sortable_column_names.include?(name))
    end
    model_name = Struct.new(:route_key) do
      def human(count:)
        count == 2 ? 'Widgets' : 'Widget'
      end
    end.new('widgets')
    model = Struct.new(:model_name, :primary_key).new(model_name, 'id')
    search_column = Struct.new(:name, :label)
    configured_search_columns =
      if configured_search_column_data
        configured_search_column_data.map { |name, label| search_column.new(name, label) }
      else
        [search_column.new(:case_number, 'Case number'), search_column.new(:summary, nil)]
      end
    search_columns = Struct.new(:columns) do
      delegate :any?, to: :columns

      def visible_columns(**options)
        raise 'search description must not apply authorization' unless options[:skip_authorization]
        raise 'search columns must be flattened' unless options[:flatten]

        columns
      end
    end.new(configured_search_columns)
    search_config = Struct.new(:columns).new(search_columns)
    actions = [:list]
    actions << :search if search_action
    actions << :config_list if config_list_action
    security_config = Struct.new(:current_user_method).new(:current_user)
    core = Struct.new(:model, :_columns_hash, :columns, :actions, :search, :security).new(
      model,
      {'id' => database_column},
      active_scaffold_columns,
      actions,
      search_config,
      security_config
    )
    if config_list_action
      named_view_class = Struct.new(:name, :security_method)
      config_list = Struct.new(:named_views, :named_views_method, :save_to_user).new(
        named_views.map { |name| named_view_class.new(name, named_view_security_methods[name]) },
        (:config_list_views if saved_list_views),
        (:config_list_for if saved_list_views)
      )
      core.define_singleton_method(:config_list) { config_list }
    end
    configure_active_record_core(core)
    mcp_config = list_mcp_config(core, name: mcp_name, label: mcp_label)
    sorting = default_sorting&.map do |name, direction|
      column = active_scaffold_columns.find { |candidate| candidate.name == name.to_s }
      [column, direction]
    end
    action_config =
      if action_config_without_sorting
        Struct.new(:per_page, :filters).new(per_page || 20, action_filters)
      else
        Struct.new(:per_page, :filters, :sorting).new(per_page || 20, action_filters, sorting)
      end

    ActiveScaffold::MCP::ListToolGenerator.generate_tool_for(
      controller_class: controller_class,
      action_name: :list,
      action_config: action_config,
      mcp_config: mcp_config,
      settings: settings
    )
  end

  def build_show_tool_class(settings = nil, primary_key: 'id', actions: [:show], **keyword_settings)
    settings = (settings || {}).merge(keyword_settings)
    id_column = Struct.new(:name, :type).new('id', :integer)
    case_number_column = Struct.new(:name, :type).new('case_number', :string)
    name_column = Struct.new(:name, :type).new('name', :string)
    active_column = Struct.new(:name, :type).new('active', :boolean)
    reported_at_column = Struct.new(:name, :type).new('reported_at', :datetime)
    model_name = Struct.new(:route_key) do
      def human(count:)
        count == 2 ? 'Widgets' : 'Widget'
      end
    end.new('widgets')
    model = Struct.new(:model_name, :primary_key).new(model_name, primary_key)
    model.define_singleton_method(:authorized_for?) { |_options| true }
    core = Struct.new(:model, :_columns_hash, :actions).new(
      model,
      {
        'id' => id_column,
        'case_number' => case_number_column,
        'name' => name_column,
        'active' => active_column,
        'reported_at' => reported_at_column
      },
      actions
    )
    configure_active_record_core(core)
    mcp_config = list_mcp_config(core)
    action_config = Struct.new(:columns).new([])

    ActiveScaffold::MCP::ShowToolGenerator.generate_tool_for(
      controller_class: Class.new,
      action_name: :show,
      action_config: action_config,
      mcp_config: mcp_config,
      settings: settings
    )
  end

  def list_mcp_config(core, name: nil, label: nil)
    Struct.new(:core, :name, :label) do
      def each_tool_key; end
    end.new(
      core,
      name || core.model.model_name.route_key,
      label || core.model.model_name.human(count: 2)
    )
  end

  def configure_active_record_core(core)
    core.define_singleton_method(:active_record?) { true }
    core.define_singleton_method(:mongoid?) { false }
    core
  end

  def generator_factory_action_config(crud_type, columns)
    Struct.new(:crud_type, :columns).new(crud_type, columns)
  end

  def generator_returning(result)
    Object.new.tap do |generator|
      generator.define_singleton_method(:generate_tool_for) { |**| result }
    end
  end

  def generator_factory_core(configs = {}, custom_actions: nil, **keyword_configs)
    configs = configs.merge(keyword_configs)
    Struct.new(:actions, :custom_actions) do
      def model_id = :widgets

      define_method(:initialize) do |action_configs, custom|
        @action_configs = action_configs
        super(action_configs.keys, custom)
      end

      define_method(:[]) { |action_name| @action_configs[action_name.to_sym] }
    end.new(configs, custom_actions)
  end

  def generator_factory_mcp_config(core, actions = {}, **keyword_actions)
    actions = actions.merge(keyword_actions)
    ActiveScaffold::Config::MCP.new(core).tap do |config|
      actions.each { |name, settings| config.expose(name, settings) }
    end
  end

  def with_mcp_defaults
    global = ActiveScaffold::Config::MCP
    tools = global.duplicate_tools
    defaults = global.duplicate_defaults
    sets = global.filter_column_sets
    yield global
  ensure
    global.instance_variable_set(:@tools, tools)
    global.instance_variable_set(:@action_defaults, defaults)
    global.filter_column_sets = sets
  end
end
