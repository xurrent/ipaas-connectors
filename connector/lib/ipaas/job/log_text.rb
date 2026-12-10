module IPaaS
  module Job
    module LogText
      REPLACEMENT_CHARACTER = "\uFFFD".freeze

      module_function

      def line(value)
        return JSON.generate(utf8(value)) if value.is_a?(Hash) || value.is_a?(Array)

        utf8(value.to_s)
      end

      def utf8(value)
        case value
        when String then utf8_string(value)
        when Hash then value.to_h { |key, item| [utf8(key), utf8(item)] }
        when Array then value.map { |item| utf8(item) }
        when Exception then utf8_string(value.to_s)
        else value
        end
      end

      def utf8_string(string)
        return string if string.encoding == Encoding::UTF_8 && string.valid_encoding?

        if string.encoding == Encoding::BINARY
          utf8 = string.dup.force_encoding(Encoding::UTF_8)
          return utf8 if utf8.valid_encoding?

          return utf8.byteslice(0, utf8.scrub(REPLACEMENT_CHARACTER).byteindex(REPLACEMENT_CHARACTER))
        end

        string.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      end
    end
  end
end
