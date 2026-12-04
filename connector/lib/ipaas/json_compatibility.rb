require 'json'

module IPaaS
  module JsonCompatibility
    PARSE_DEFAULTS = { allow_duplicate_key: true, allow_comments: true }.freeze
    GENERATE_DEFAULTS = { allow_duplicate_key: true }.freeze
    RELABEL_COUNT = :ipaas_json_relabel_count
    LIBRARY_PATH = %r{/(?:json|active_support)/|/ipaas/json_compatibility\.rb\z}

    class << self
      def parse_options(positional_options, keyword_options)
        return PARSE_DEFAULTS if positional_options.nil? && keyword_options.empty?

        PARSE_DEFAULTS.merge(positional_options.to_h, keyword_options)
      end

      def generate_options(options)
        options.nil? ? GENERATE_DEFAULTS : GENERATE_DEFAULTS.merge(options.to_h)
      end

      def with_binary_retry(value)
        yield value
      rescue JSON::GeneratorError => e
        raise unless utf8_text(e.invalid_object)

        started = clock
        relabelling = Relabelling.new
        json = yield relabelling.copy(value)
        log_relabelled(relabelling.count, started)
        json
      end

      def counting_relabels
        outer_count = Thread.current[RELABEL_COUNT]
        Thread.current[RELABEL_COUNT] = 0
        started = clock
        json = yield
        count = Thread.current[RELABEL_COUNT]
        log_relabelled(count, started) if count > 0
        json
      ensure
        Thread.current[RELABEL_COUNT] = outer_count
      end

      def relabelling_as_json(as_json)
        proc { |value, is_key| relabelled_or_as_json(value, is_key, as_json) }
      end

      def utf8_text(value)
        return unless value.is_a?(String) && value.encoding == Encoding::BINARY && !value.ascii_only?

        text = String.new(value, encoding: Encoding::UTF_8)
        text if text.valid_encoding?
      end

      private

      def relabelled_or_as_json(value, is_key, as_json)
        text = utf8_text(value)
        return as_json ? as_json.call(value, is_key) : value unless text

        Thread.current[RELABEL_COUNT] += 1 if Thread.current[RELABEL_COUNT]
        text
      end

      def log_relabelled(count, started)
        milliseconds = ((clock - started) * 1000).round(1)
        call_site = caller_locations.find { |location| !LIBRARY_PATH.match?(location.path) }
        IPaaS.default_logger.warn(
          "JSON relabelled #{count} BINARY strings as UTF-8 in #{milliseconds} ms at #{call_site}"
        )
      end

      def clock
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end

    class Relabelling
      attr_reader :count

      def initialize
        @copies = {}.compare_by_identity
        @count = 0
      end

      def copy(value)
        case value
        when Hash, Array then @copies.fetch(value) { copy_container(value) }
        else relabel(value, value.to_s)
        end
      end

      private

      def copy_container(value)
        container = @copies[value] = value.is_a?(Hash) ? {}.compare_by_identity : []
        if value.is_a?(Hash)
          value.each { |key, item| container[copy(key)] = copy(item) }
        else
          value.each { |item| container << copy(item) }
        end
        container
      end

      def relabel(value, text)
        relabelled = JsonCompatibility.utf8_text(text)
        return value unless relabelled

        @count += 1
        relabelled
      end
    end

    module Parsing
      def parse(source, positional_options = nil, **keyword_options)
        super(source, **JsonCompatibility.parse_options(positional_options, keyword_options))
      end
    end

    module Generating
      def generate(object, options = nil, io = nil)
        options = JsonCompatibility.generate_options(options)
        json = JsonCompatibility.with_binary_retry(object) { |value| super(value, options, nil) }
        return json unless io

        io.write(json)
        io
      end
    end

    module CoderDefaults
      def initialize(**options, &as_json)
        as_json ||= options[:as_json]
        super(**PARSE_DEFAULTS, **options.except(:as_json), &JsonCompatibility.relabelling_as_json(as_json))
      end

      def dump(object, io = nil)
        JsonCompatibility.counting_relabels { super }
      end
    end
  end
end

JSON.singleton_class.prepend(IPaaS::JsonCompatibility::Parsing)
JSON::State.singleton_class.prepend(IPaaS::JsonCompatibility::Generating)
JSON::Coder.prepend(IPaaS::JsonCompatibility::CoderDefaults)
