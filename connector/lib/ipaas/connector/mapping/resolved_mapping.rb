module IPaaS
  module Connector
    module Mapping
      class ResolvedMapping < HashWithIndifferentAccess
        include IPaaS::Connector::Common::Model

        DYNAMIC_MAPPING_TYPES = [:proc, :variable, :runbook_variable, :nested].freeze
        COERCED_SCHEMA_FIELD_MSG =
          "Schema entry '%<field>' must be an object with an id, label and type; it was treated as a text field.".freeze
        IGNORED_SCHEMA_FIELD_MSG =
          "Schema entry '%<field>' is not a valid field definition and was ignored.".freeze
        CONTAINS_ITSELF_MSG = "Field '%<field>' contains itself: an array or hash in its value includes itself.".freeze

        class << self
          attr_accessor :resolution_observer

          def tracking_resolution(context, &block)
            observer = resolution_observer
            return yield unless observer

            observer.call(context, &block)
          end
        end

        attr_accessor :context, :base_error
        attr_reader :nesting
        attribute :fields, type: [IPaaS::Connector::Schema::Field]
        attribute :mapping, type: [IPaaS::Connector::Mapping::FieldMapping]

        validate :mapping_valid?
        validate :add_base_error

        # delegate hash (manipulation) methods to the plain hash version
        delegate :slice, :slice!, :except, :except!, to: :to_hash

        def initialize(context, schema_fields, mapping, nesting: 1)
          super()
          @context = context
          @nesting = nesting
          @fields = schema_fields
          @mapping = IPaaS::Connector::Mapping::FieldMapping.parse(mapping)
        end

        def resolve
          @array_positions = Hash.new(0)
          self.mapping.each do |field_mapping|
            schema_field(field_mapping.field_id) { |field| resolve_entry(field, field_mapping) }
          end
          resolve_default_fields
          self
        end

        def to_hash
          super.with_indifferent_access
        end

        def with_indifferent_access
          to_hash
        end

        def dup
          to_hash
        end

        def to_json(*_args)
          JSON.generate(to_hash)
        end

        protected

        def values_unknown_until_run?
          fields.any? { |field| filled_by_run?(field, self[field.id]) }
        end

        private

        def resolve_entry(field, field_mapping)
          @array_entry = field_mapping if field.array
          add_resolved(field, resolve_field(field, field_mapping))
        ensure
          @array_entry = nil
        end

        def add_resolved(field, resolved_value)
          return if unstorable?(field, resolved_value)
          return add_resolved_array(field, resolved_value) if field.array

          mapping_error(field, "Field '%<field>' is mapped twice.") if self.key?(field.id)
          return flag_unresolved(field, resolved_value) if unresolved_value?(resolved_value)

          reporting_raises(field) do
            resolved_value = field.type_def.resolve(resolved_value, context: context)
            validate_field(field, resolved_value)
            self[field.id] = resolved_value
          end
        end

        def add_resolved_array(field, resolved_value)
          resolved_value = [resolved_value] unless resolved_value.is_a?(Array)
          first_position = reserve_array_positions(field, resolved_value.size)
          resolved_values = resolved_value.each.with_index(first_position).filter_map do |element_value, position|
            resolve_array_element(field, element_value, position)
          end
          self[field.id] = (self[field.id] || []) + resolved_values
        end

        def reserve_array_positions(field, count)
          @array_positions[field.id].tap { @array_positions[field.id] += count }
        end

        def resolve_array_element(field, element_value, index)
          designator = "#{field.id}[#{index}]"
          return flag_unresolved(field, element_value, designator) if unresolved_value?(element_value)

          flag_malformed_schema_field(field, element_value, index)
          reporting_raises(field, designator) do
            field.type_def.resolve(element_value, context: context).tap do |resolved_element_value|
              validate_field(field, resolved_element_value, field_designator: designator)
            end
          end
        end

        def unstorable?(field, value)
          max_depth = depth_left_for(field, value)
          message = case NestingCheck.problem(value, max_depth: max_depth)
                    when :contains_itself then CONTAINS_ITSELF_MSG
                    when :too_deep then too_deep_message(max_depth)
                    end
          return false unless message

          flag_unstorable(field, message)
          true
        end

        def depth_left_for(field, value)
          NestingCheck::MAX_DEPTH - @nesting - (field.array && !value.is_a?(Array) ? 1 : 0)
        end

        def too_deep_message(max_depth)
          "Field '%<field>' is nested too deeply: its value goes more than #{max_depth} levels deep."
        end

        def flag_unstorable(field, message)
          return mapping_error(field, message) if @validating_mapping

          errors.add(:base, interpolate_error_message(message, field.id.to_s, []))
        end

        def unresolved_value?(value)
          IPaaS::Connector::Common::UnresolvedNode.within?(value)
        end

        # A value the connector cannot handle costs its own field; outside the validating pass
        # there is nowhere to record that, so the raise has to keep travelling.
        def reporting_raises(field, field_designator = nil)
          yield
        rescue StandardError, SystemStackError => e
          raise unless @validating_mapping

          mapping_error(field, "Field '%<field>' raised #{e.class}: #{decodable(e.message)}", field_designator)
          nil
        end

        def decodable(text)
          text.to_s.dup.force_encoding(Encoding::UTF_8).scrub
        end

        def flag_unresolved(field, value, field_designator = nil)
          unresolved_nodes(value).each { |node| mapping_error(field, node.message, field_designator) }
          nil
        end

        def unresolved_nodes(value)
          IPaaS::Connector::Common::UnresolvedNode.all_within(value)
        end

        def flag_malformed_schema_field(field, element_value, index)
          return unless field.type_def == IPaaS::Connector::Types::SchemaFieldType
          return if element_value.is_a?(Hash) || element_value.is_a?(IPaaS::Connector::Schema::Field)

          coerced = (element_value.is_a?(String) || element_value.is_a?(Symbol)) && element_value.to_s.present?
          message = coerced ? COERCED_SCHEMA_FIELD_MSG : IGNORED_SCHEMA_FIELD_MSG
          mapping_error(field, message, "#{field.id}[#{index}]")
        end

        def resolve_default_fields
          fields.select(&:default).reject(&:disabled).each do |default_field|
            self[default_field.id] = default_field.default.deep_dup unless self.key?(default_field.id)
          end
        end

        def mapping_valid?
          @validating_mapping = true
          @nested_unseen_by_validation = []
          clear # clear the hash
          mapping.each { |field_mapping| field_mapping.errors.clear } # clear field mapping errors
          clear_nested_field_mapping_errors
          resolve # re-resolve to collect errors on individual resolved field values
          validate_fields # validations on groups of fields
          report_nested_unseen_by_validation
          @validating_mapping = false
        end

        def add_base_error
          return unless @base_error

          errors.add(:base, decodable(@base_error.message))
          local_trace = @base_error.backtrace.filter_map { |trace| trace[%r{(/connectors?/.*)$}, 1] }
          errors.add(:base, local_trace.join("\n"))
        end

        def mapping_error(field, message, field_designator = nil, custom_errors = [], entry: @array_entry)
          return unless @validating_mapping
          field_designator = field.try(:id)&.try(:to_s) if field_designator.nil?

          # cannot use format() as message can be an invalid pattern
          msg = interpolate_error_message(message, field_designator, custom_errors)
          errors.add(:base, msg, field_designator: field_designator)

          return unless field

          (entry ? [entry] : field_mappings_for(field)).each do |field_mapping|
            field_mapping.errors.add(:base, msg, field_designator: field_designator)
          end
        end

        def interpolate_error_message(message, field_designator, custom_errors)
          # cannot use format() as message can be an invalid pattern
          msg = message.gsub('%<field>') { field_designator }
          msg.gsub('%<custom_errors>') do
            if custom_errors.present?
              " #{custom_errors.join('; ').strip}"
            else
              ''
            end
          end
        end

        def schema_field(field_id)
          fields.detect { |field| field.id == field_id }.tap do |field|
            yield field if field && !field.disabled
          end
        end

        def resolve_field(field, field_mapping)
          return field_mapping.fixed unless field_mapping.fixed.nil?
          DYNAMIC_MAPPING_TYPES.each do |type|
            value = field_mapping.send(type)
            return send(:"resolve_#{type}", field, value) if value.present?
          end

          nil # explicit nil, no default please
        end

        def resolve_proc(field, proc, params = nil, attribute: nil)
          ResolvedMapping.tracking_resolution(context) do
            log_attribute = "#{attribute} " if attribute.present?
            proc_helper = proc_helper_for(field, proc, log_attribute)
            begin
              proc_helper.execute_if_valid(*params)
            # SystemStackError is not a StandardError; catch it so a self-referential proc degrades to a field error.
            rescue StandardError, SystemStackError => e
              mapping_error(field, "Field '%<field>' #{log_attribute}code raised #{e.class}: #{decodable(e.message)}")
            end
          end
        end

        def proc_helper_for(field, proc, log_attribute)
          on_invalid = ->(msg) { mapping_error(field, "Field '%<field>' #{log_attribute}code invalid: #{msg}") }
          IPaaS::Connector::Common::ProcHelper.new(context, proc, on_invalid: on_invalid,
                                                                  connector: field.try(:connector))
        end

        def resolve_variable(field, variable)
          resolve_proc(field, %(environment[:"#{variable}"]))
        end

        def resolve_runbook_variable(field, variable)
          resolve_proc(field, %(runbook&.read_variable("#{variable}")))
        end

        def resolve_nested(field, mapping)
          nesting = @nesting + (field.array ? 2 : 1)
          ResolvedMapping.new(self.context, field.fields, mapping, nesting: nesting).resolve.tap do |nested|
            next unless unseen_by_validation?(field, nested)

            @nested_unseen_by_validation << [field, nested, @array_entry, entry_designator(field)]
          end
        end

        def entry_designator(field)
          field.array ? "#{field.id}[#{@array_positions[field.id]}]" : field.id.to_s
        end

        def unseen_by_validation?(field, nested)
          return false unless @validating_mapping && nested.errors.any?

          nested.blank? || !field.type_def.equal?(IPaaS::Connector::Types::NestedType)
        end

        def report_nested_unseen_by_validation
          @nested_unseen_by_validation.each do |field, nested, entry, designator|
            add_nested_field_errors(field, nested, designator, entry: entry)
          end
        end

        # called when all fields have been resolved
        def validate_fields
          fields.each do |field|
            # if field is not nested and could not be resolved no need to do additional checks
            next if field_validation_errors?(field) && !field.type_def.nested?

            value = self[field.id]
            # Structural mismatch: variable mapped to a nested field. Check even in designer mode
            # because this is a mapping configuration error, not a missing value.
            validate_variable_nesting_mismatch(field, value)
            validate_mapped(field)
            next if mapped_nil_in_designer_mode?(field, value)

            validate_required(field, value)
            validate_min_length(field, value)
            validate_max_length(field, value)
          end
        end

        def mapped_nil_in_designer_mode?(field, value)
          filled_by_run?(field, value) && (context.try(:runbook).nil? || context.runbook.designer_mode?)
        end

        def filled_by_run?(field, value)
          return false if value.present?

          field_mapping = mapping.detect { |m| m.field_id == field.id }
          return false unless field_mapping

          (DYNAMIC_MAPPING_TYPES - [:variable]).any? { |type| !field_mapping.send(type).nil? }
        end

        def validate_required(field, value)
          return unless field.required && value.blank? && value != false && !field.disabled

          mapping_error(field, "Field '%<field>' is required.")
        end

        def validate_mapped(field)
          return unless field.mapping_required && !field.disabled
          return if field_mappings_for(field).any? { |field_mapping| mapped?(field_mapping) }

          mapping_error(field, "Field '%<field>' is required.")
        end

        def mapped?(field_mapping)
          IPaaS::Connector::Mapping::FieldMapping::LEAF_MAPPING_TYPES.any? { |type| !field_mapping.send(type).nil? } ||
            Array(field_mapping.nested).any? { |nested| mapped?(nested) }
        end

        def validate_min_length(field, value)
          return unless field.min_length && value.respond_to?(:size)
          return unless value.size < field.min_length

          mapping_error(field, "Length of field '%<field>' should be at least #{field.min_length}.")
        end

        def validate_max_length(field, value)
          return unless field.max_length && value.respond_to?(:size)
          return unless value.size > field.max_length

          mapping_error(field, "Length of field '%<field>' should be at most #{field.max_length}.")
        end

        # called when a single field has been resolved
        def validate_field(field, value, field_designator: field.id.to_s)
          return unless @validating_mapping && value.present?
          return if field_validation_errors?(field, field_designator)
          return validate_unbuilt_nested_value(field, value, field_designator) if unbuilt_nested_value?(field, value)
          return unless valid_type_def_type?(field, value, field_designator)

          prune_superfluous_nested_fields!(field, value)
          validate_field_value(field, value, field_designator)
        end

        def validate_field_value(field, value, field_designator)
          validate_nested_field(field, value, field_designator)
          validate_pattern(field, value, field_designator)
          validate_min(field, value, field_designator)
          validate_max(field, value, field_designator)
          validate_min_date(field, value, field_designator)
          validate_max_date(field, value, field_designator)
          validate_validator(field, value, field_designator)
          validate_enumeration(field, value, field_designator)
          validate_type_def(field, value, field_designator)
        end

        def prune_superfluous_nested_fields!(field, value)
          return prune_array_fields!(field, value) if field.array && value.is_a?(Array)
          return unless nested_hash?(field, value)

          remove_extra_fields!(value, valid_field_ids_for(field)) if field.remove_unmapped_fields
          prune_nested_fields_recursively(field, value)
        end

        def nested_hash?(field, value)
          field.type_def.nested? && value.is_a?(Hash)
        end

        def valid_field_ids_for(field)
          field.fields.compact.flat_map { |f| [f.id.to_sym, f.id.to_s] }
        end

        def remove_extra_fields!(value, valid_ids)
          extra_fields = value.keys - valid_ids
          extra_fields.each { |key| value.delete(key) }
        end

        def prune_array_fields!(field, value)
          return unless field.remove_unmapped_fields

          value.each do |element_value|
            prune_superfluous_nested_fields!(field, element_value)
          end
        end

        def prune_nested_fields_recursively(field, value)
          value.each do |key, nested_value|
            nested_field = find_nested_field(field, key)
            next unless nested_field

            prune_superfluous_nested_fields!(nested_field, nested_value)
          end
        end

        def find_nested_field(field, key)
          field.fields.compact.find { |f| f.id == key || f.id.to_s == key.to_s }
        end

        def validate_nested_field(field, value, field_designator)
          return unless field.type_def.nested?
          return if mapped_nil_in_designer_mode?(field, value)

          resolved_value = if value.respond_to?(:valid?)
                             value
                           elsif value.is_a?(Hash)
                             fixed_mapping = IPaaS::Connector::Mapping::FieldMapping.fixed_mapping(value)
                             ResolvedMapping.new(self.context, field.fields, fixed_mapping)
                           end
          return if resolved_value.nil? || resolved_value.valid?

          add_nested_field_errors(field, resolved_value, field_designator)
        end

        def unbuilt_nested_value?(field, value)
          value.is_a?(ResolvedMapping) && !value.is_a?(field.type_def.ruby_class)
        end

        def validate_unbuilt_nested_value(field, value, field_designator)
          @nested_unseen_by_validation.reject! { |_field, nested| nested.equal?(value) }
          return add_nested_field_errors(field, value, field_designator) unless value.valid?
          return if context.try(:runbook)&.designer_mode? && value.values_unknown_until_run?

          mapping_error(field, "Field '%<field>' could not be built as a #{field.type_def.ruby_class} " \
                               'from its nested fields.', field_designator)
        end

        def add_nested_field_errors(field, resolved_value, field_designator, entry: @array_entry)
          resolved_value.errors.full_messages.each do |message|
            mapping_error(field, "Nested field '%<field>' invalid: #{message}", field_designator, entry: entry)

            populate_individual_nested_field_errors(field, message, entry)
          end
        end

        def populate_individual_nested_field_errors(field, message, entry)
          nested_field_mapping = nested_field_mapping_named(field, message[/\AField '([^']+)'/, 1], entry)
          return if nested_field_mapping.nil? || nested_field_mapping.errors[:base].include?(message)

          nested_field_mapping.errors.add(:base, message)
        end

        def nested_field_mapping_named(field, field_id, entry)
          parent_field_mapping = entry || mapping.detect { |m| m.field_id == field.id }
          parent_field_mapping&.nested&.detect { |nested| nested.field_id.to_s == field_id }
        end

        def validate_pattern(field, value, field_designator)
          return unless field.pattern
          return if value.to_s.match?(field.pattern)

          mapping_error(field,
                        "Field '%<field>' should confirm to pattern #{field.pattern.inspect}.",
                        field_designator)
        end

        def validate_min(field, value, field_designator)
          return unless field.min

          number_value = value_to_number(value)
          return unless number_value && number_value < value_to_number(field.min)

          mapping_error(field, "Field '%<field>' should be at least #{field.min}.", field_designator)
        end

        def validate_max(field, value, field_designator)
          return unless field.max

          number_value = value_to_number(value)
          return unless number_value && number_value > value_to_number(field.max)

          mapping_error(field, "Field '%<field>' should be at most #{field.max}.", field_designator)
        end

        def validate_min_date(field, value, field_designator)
          return unless field.min_date

          date_value = value_to_date(value)
          min = value_to_date(field.min_date)
          return unless date_value && min && date_value < min

          mapping_error(field, "Field '%<field>' should be on or after #{field.min_date}.", field_designator)
        end

        def validate_max_date(field, value, field_designator)
          return unless field.max_date

          date_value = value_to_date(value)
          max = value_to_date(field.max_date)
          return unless date_value && max && date_value > max

          mapping_error(field, "Field '%<field>' should be on or before #{field.max_date}.", field_designator)
        end

        def validate_validator(field, value, field_designator)
          return unless field.validator.present?
          return if resolve_proc(field, field.validator, [value], attribute: 'validator')

          mapping_error(field, "Field '%<field>' is not valid.", field_designator)
        end

        def validate_enumeration(field, value, field_designator)
          return unless field.enumeration.present?
          return if field.enumeration.detect { |enum| enum[:id] == value }

          allowed_values = field.enumeration.pluck(:id).join(', ')
          mapping_error(field, "Field '%<field>' should be one of #{allowed_values}.", field_designator)
        end

        def validate_type_def(field, value, field_designator)
          return if value.blank? && value != false
          errors = []
          return if field.type_def.valid?(value, errors)

          mapping_error(field, "Field '%<field>' is invalid.%<custom_errors>", field_designator, errors)
        end

        def valid_type_def_type?(field, value, field_designator)
          validate_type_def_type(field, value, field_designator)

          result = any_errors?(self) do |options|
            options[:field_designator].nil? || options[:field_designator] == field_designator
          end

          !result
        end

        def validate_type_def_type(field, value, field_designator)
          return true if (value.blank? && value != false) || value.is_a?(field.type_def.ruby_class)

          msg = if variable_on_nested_field?(field)
                  variable_nesting_mismatch_message
                else
                  type_mismatch_message(field, value)
                end
          mapping_error(field, msg, field_designator)
        end

        def validate_variable_nesting_mismatch(field, value)
          return unless value.blank? && variable_on_nested_field?(field)

          mapping_error(field, variable_nesting_mismatch_message)
        end

        def variable_on_nested_field?(field)
          return false unless field.type_def.nested?
          return false if field.type_def.variable_resolvable?

          field_mapping = mapping.detect { |m| m.field_id == field.id }
          field_mapping && (field_mapping.variable.present? || field_mapping.runbook_variable.present?)
        end

        def variable_nesting_mismatch_message
          "Field '%<field>' expects nested values but a variable was provided. " \
            'Use the Nested option to map variables to individual sub-fields.'
        end

        def type_mismatch_message(field, value)
          "Type of field '%<field>' invalid, expected #{field.type_def.ruby_class} found #{value.class}."
        end

        def value_to_number(value)
          return value.to_f if value.respond_to?(:to_f)
          return value.to_i if value.respond_to?(:to_i)
          return value.to_time.to_i if value.respond_to?(:to_time) # Dates
          nil
        end

        def value_to_date(value)
          return if value.blank?
          return value.to_date if value.is_a?(Date) || value.is_a?(Time)

          Date.iso8601(value.to_s)
        rescue StandardError
          nil
        end

        def field_validation_errors?(field, field_designator = nil)
          field_mappings_for(field).any? do |field_mapping|
            any_errors?(field_mapping) do |options|
              field_designator.nil? || field_designator == options[:field_designator]
            end
          end
        end

        def any_errors?(mapping)
          mapping.errors.where(:base).any? { |error| yield(error.options) }
        end

        def field_mappings_for(field)
          mapping.select { |field_mapping| field_mapping.field_id == field.id }
        end

        def clear_nested_field_mapping_errors
          mapping.each do |field_mapping|
            clear_nested_errors_recursively(field_mapping)
          end
        end

        def clear_nested_errors_recursively(field_mapping)
          field_mapping.nested&.each do |nested|
            nested.errors.clear
            clear_nested_errors_recursively(nested)
          end
        end
      end
    end
  end
end
