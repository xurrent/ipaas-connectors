module IPaaS
  module Connector
    class ActionTemplate
      include IPaaS::Connector::Common::Model
      include IPaaS::Connector::Common::UuidMixin
      include IPaaS::Job::Context # for validation of (schema) functions
      include IPaaS::Connector::Dsl::HelpersMixin
      include IPaaS::Connector::Common::Sealing::Member

      attr_reader :connector

      attribute :name, required: true, length: { in: 4..120 }
      attribute :avatar, format: { with: IPaaS::Connector::Types::AVATAR_REGEXP }
      attribute :description
      attribute :nested, type: Boolean, default: false
      attribute :disable_output_schema_name_mapping, type: Boolean, default: false

      schema :input_schema
      schema :output_schema, array: true
      schema :iteration_state_schema

      function :run, required: true

      validate :output_schema_reference_lengths_valid?

      def to_h_ref
        IPaaS::Connector::Common::Serializer.to_h(self, :uuid)
      end

      private

      def output_schema_reference_lengths_valid?
        IPaaS::Connector::Runbook.output_schema_references_too_long_messages(output_schemas).each do |message|
          errors.add(:base, message)
        end
      end
    end
  end
end
