module IPaaS
  module Connector
    # Instance of an inbound or outbound connection.
    #
    # One is created by parsing a (JSON) hash where the `config_mapping` will be resolved
    # and used as the configuration for the connection.
    class Connection
      extend IPaaS::Connector::Common::ProcRules::ProcSafe

      CONFIG_TESTER_STATUSES = [:success, :failed, :error].freeze
      INCORRECT_SETUP_MESSAGE = 'The inbound connection is set up incorrectly.'.freeze

      proc_safe :setup_info, :config_tester

      include IPaaS::Connector::Common::Model
      include IPaaS::Connector::Common::UuidMixin
      include IPaaS::Job::Context

      attribute :version # GIT commit ID
      attribute :name, required: true, length: { in: 3..120 }
      attribute :direction, required: true, type: Symbol
      attribute :description
      attribute :connector, type: Connector
      attribute :config_mapping, type: [IPaaS::Connector::Mapping::FieldMapping]

      attr_accessor :solution, :connector_reference
      delegate :account_id, to: :solution, allow_nil: true
      attr_accessor :runbook # dynamic for runbook variables

      schema :config_schema # deep copy of connection template config schema

      validate :connector_available?
      validate :direction_valid?
      validate :config_mapping_valid?

      class << self
        def parse(connection, resolve: true, tolerant: false, name: nil)
          hash = IPaaS::Connector::Common::Serializer.parse(connection, with_uuid: true, tolerant: tolerant, name: name)
          raise IPaaS::Error, 'Connection must be a hash.' unless hash.is_a?(Hash)
          refuse_non_text_uuid!(hash)
          hash = loaded_binary_as_text(hash).deep_symbolize_keys

          Connection.new(hash[:uuid]).tap do |new_connection|
            copy_connection_values(new_connection, hash)
            new_connection.valid? if resolve # triggers resolve
          end
        end

        private

        def copy_connection_values(connection, hash)
          connection.name = loaded_text(hash[:name])
          connection.direction = IPaaS::Connector::Common::UnresolvedNode.symbolize(hash[:direction])
          connection.description = loaded_text(hash[:description])
          connection.connector_reference = hash.dig(:connector, :uuid)
          connection.connector = IPaaS::Connector.by_uuid(connection.connector_reference)
          connection.config_mapping = Array(hash[:config_mapping]).map do |cm|
            IPaaS::Connector::Mapping::FieldMapping.parse(cm)
          end
          connection_template = connection.connection_definition
          connection.copy_schema_blocks_from(connection_template, :config_schema) if connection_template
        end
      end

      def to_h
        IPaaS::Connector::Common::Serializer.to_h(self, :uuid, :name, :direction, :description, :connector,
                                                  :config_mapping).tap do |hash|
          hash[:connector] = { uuid: missing_connector_uuid } if missing_connector_uuid
        end
      end

      def to_h_ref
        IPaaS::Connector::Common::Serializer.to_h(self, :uuid)
      end

      def update_runbook_variable(id_was, new_id)
        updated = false
        config_mapping.each do |mapping|
          updated |= mapping.update_runbook_variable(id_was, new_id)
        end
        updated
      end

      def uses_runbook_variables?
        config_mapping.any?(&:uses_runbook_variables?)
      end

      def config(resolve: false)
        return @config if defined?(@config) && !resolve

        @config = nil # Prevents infinite recursion when a config proc references config; see https://xurrent-support.xurrent.com/requests/80551553
        result = config_schema.resolve(self, config_mapping) do |values|
          @config = values
        end
        @config ||= result
      end

      def inbound?
        direction == :inbound
      end

      def outbound?
        direction == :outbound
      end

      # 'direction' is already in use :(
      def inbound_outbound_internal
        return :inbound if inbound?
        configurable? ? :outbound : :internal
      end

      def configurable?
        config_schema.fields.any?
      end

      def validate_request(request)
        return unless inbound? && connection_definition

        connection_definition.validators.each do |validator|
          IPaaS::Connector::Authentication::Inbound.module(validator).validate_request(self, request)
        end
        connection_definition.call_function(:validate, self, request)
      rescue IPaaS::Encryption::Errors::InvalidHashedCredential => e
        fail_job!("#{INCORRECT_SETUP_MESSAGE} #{e.message}")
      end

      def authenticate_request(request)
        return unless outbound? && connection_definition

        connection_definition.authenticators.each do |authenticator|
          IPaaS::Connector::Authentication::Outbound.module(authenticator).authenticate_request(self, request)
        end
        connection_definition.call_function(:authenticate, self, request)
      end

      def setup_info
        return unless connection_definition
        return outbound_setup_info if outbound?
        inbound_setup_info if inbound?
      rescue IPaaS::Encryption::Errors::InvalidHashedCredential => e
        IPaaS.default_logger.warn("Setup info for connection '#{uuid}' skipped: #{e.message}")
        nil
      end

      def config_tester
        return { status: :error, message: 'Connector does not provide a config tester.' } unless config_tester?
        return { status: :error, message: 'Connection configuration is invalid.' } unless config.valid?

        normalize_config_tester_result(connection_definition.call_function(:config_tester, self))
      rescue StandardError => e
        return { status: :error, message: 'The connection test timed out.' } if config_tester_timeout?(e)
        { status: :error, message: e.message }
      end

      # Whether the test feature is available, without executing it.
      def config_tester?
        outbound? && connection_definition&.config_tester.present?
      end

      def provision
        raise('Cannot provision connection when the config is invalid.') unless config.valid?
        connection_definition.call_function(:provision, self) if outbound?
      end

      def deprovision
        connection_definition.call_function(:deprovision, self) if outbound?
      end

      def connection_definition
        connector&.send(:"#{direction}_connection")
      end

      def missing_connector_uuid
        connector_reference.presence unless connector
      end

      private

      def connector_available?
        return if connector
        return errors.add(:connector, :blank) unless missing_connector_uuid

        errors.add(:connector, "'#{missing_connector_uuid}' is not available.")
      end

      def outbound_setup_info
        connection_definition.call_function(:setup_info, self)
      end

      # Inbound setup_info aggregates each validator's setup_info block plus any
      # template-level setup_info function. Validators returning nil are skipped.
      def inbound_setup_info
        sections = connection_definition.validators.filter_map do |validator|
          IPaaS::Connector::Authentication::Inbound.module(validator).setup_info_for(self)
        end

        template_section = connection_definition.call_function(:setup_info, self)
        sections << template_section if template_section

        return nil if sections.empty?

        sections.reduce({}) { |acc, section| acc.merge(section) }
      end

      def config_tester_timeout?(error)
        return true if error.is_a?(Timeout::Error) || error.is_a?(Faraday::TimeoutError)
        return false unless error.is_a?(Faraday::ConnectionFailed)

        # Faraday wraps an open timeout in ConnectionFailed, which also
        # covers DNS and refused connections, so only its cause identifies a timeout.
        [error.cause, error.wrapped_exception].any?(Timeout::Error)
      end

      # A connector implementation returning anything but a known status means the
      # test could not be executed, so the platform always receives a usable shape.
      # Keys are symbolized as connectors may build the result from parsed JSON.
      def normalize_config_tester_result(result)
        result = result.symbolize_keys if result.is_a?(Hash)
        status = result.is_a?(Hash) ? result[:status]&.to_sym : nil
        unless CONFIG_TESTER_STATUSES.include?(status)
          return { status: :error, message: 'Test returned an invalid result.' }
        end

        { status: status, message: result[:message].to_s }
      end

      def direction_valid?
        return if inbound? || outbound?

        errors.add(:direction, 'must be one of "inbound", "outbound".')
      end

      def config_mapping_valid?
        return unless connector && (inbound? || outbound?)

        refusal = IPaaS::Job::LookupTables.fixed_table_refusal(self)
        return errors.add(:base, refusal) if refusal
        return if IPaaS::Connector::Mapping.invalid_mapping?(self, :config_mapping)

        report_mapping_validity(:config_mapping, config)
      end
    end
  end
end
