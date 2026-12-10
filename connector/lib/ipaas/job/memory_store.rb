module IPaaS
  module Job
    # For testing purposes - do not use in production!
    class MemoryStore
      attr_accessor :store

      def initialize(options = {})
        @namespace = options[:namespace]
        self.store = ActiveSupport::Cache::MemoryStore.new(options)
      end

      def read(key)
        Store.check_key_length!(@namespace, key)
        value = store.read(key)
        value = value.present? ? JSON.parse(value) : nil
        value = value.with_indifferent_access if value.is_a?(Hash)
        value
      end

      def write(key, value)
        Store.check_key_length!(@namespace, key)
        value = value.nil? ? nil : JSON.generate(value)
        store.write(key, value)
        nil
      end

      def delete(key)
        Store.check_key_length!(@namespace, key)
        store.delete(key)
      end
    end
  end
end
