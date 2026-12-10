module IPaaS
  module Job
    class KeyTooLong < IPaaS::Error
      class << self
        def check!(label, key, maximum)
          length = key.to_s.length
          return if length <= maximum

          raise self, "A #{label} can be at most #{maximum} characters; this one has #{length}."
        end
      end
    end

    module Store
      extend ActiveSupport::Concern
      extend IPaaS::Connector::Common::ProcRules::ProcSafe

      proc_safe :store, :read, :write

      # Not a StandardError to ensure these fundamental exceptions are not swallowed by standard error handlers.
      # rubocop:disable-next Lint/InheritException
      class UnresolvableStoreScope < Exception; end

      MAX_NAMESPACED_KEY_LENGTH = 512

      class << self
        def check_key_length!(namespace, key)
          prefix_length = namespace.blank? ? 0 : "#{namespace}:".length
          KeyTooLong.check!('store key in this namespace', key, MAX_NAMESPACED_KEY_LENGTH - prefix_length)
        end
      end

      included do
        def self.store_for(_, namespace: nil)
          MemoryStore.new(namespace: namespace)
        end

        def store
          @store ||= store_for
        end

        private

        def store_for
          self.class.store_for(self, namespace: store_namespace)
        end

        def store_namespace
          unique_id = try(:uuid) || try(:id)
          raise UnresolvableStoreScope, 'Unable to determine namespace for storage' unless unique_id
          "#{self.class.name}:#{unique_id}"
        end
      end
    end
  end
end

IPaaS::Job::Context.extension(IPaaS::Job::Store)
