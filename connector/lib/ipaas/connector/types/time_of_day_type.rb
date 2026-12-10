module IPaaS
  module Connector
    module Types
      module TimeOfDayType
        include IPaaS::Connector::Types::Base

        TIME_OF_DAY = /\A([012]?\d):([012345]?\d)(?::([012345]?\d))?(?:\.(\d+))?\z/
        NAMED_TIME = /(?<![\d+-])\d{1,2}:\d\d|\d[hH](?:\d\d|\b)|\dT\d{4}|(?<![\d.:])\d{1,2}[[:space:]]*[ap]\.?m\b/i
        CLOCK_TIME = /(?<![\d:])\d{1,2}(?::\d\d|h(?:\d\d)?\b)|(?<![\d.:])\d{1,2}[[:space:]]*[ap]\.?m\b|\dT\d{4}/i
        UTC_OFFSET = /
          (?:
            (?:T\d\d:\d\d|\d:\d\d:\d\d|GMT|UTC)(?:\.\d+)?
            | \d:\d\d:\d\d[^+-]*?[[:alpha:].](?=[[:space:]]+[+-]\d)
            | [^[:space:]](?=[[:space:]]+\+\d)
            | \d:\d\d(?=\+)
          )
          [[:space:]]*\K[+-](?:0\d|1[0-4])(?::?\d\d)?\z
        /ix
        RANGE_SEPARATOR = %r{[-\u2013\u2014~\u301C\uFF5E/]}
        TIME_RANGE = /
          (?:\d[h:]\d*|\d[[:space:]]*[ap]\.?m\.?)[[:space:]]*#{RANGE_SEPARATOR}[[:space:]]*\d(?!\d{3}\z)
          | (?<![\d:-])\d{1,2}[[:space:]]*#{RANGE_SEPARATOR}[[:space:]]*\d{1,2}(?:[:h]|[[:space:]]*[ap]\.?m)
        /ix
        MERIDIEM = /(?<=\d)[[:space:]]*[ap]\.?m\.?(?![[:alpha:]])/i
        LIST_OR_HASH = /[\[\]{}"]/
        DATE_WORDS = IPaaS.make_shareable(
          [*Date::MONTHNAMES, *Date::ABBR_MONTHNAMES, *Date::DAYNAMES, *Date::ABBR_DAYNAMES, 'T', 'Z', 'h', 'hr', 'hrs',
           'uhr',].compact.map(&:downcase)
        )
        PLAIN_VALUES = [String, Symbol, Numeric, TrueClass, FalseClass, NilClass].freeze
        DATE_PARSE_LIMIT = 128

        class << self
          def ruby_class
            String
          end

          def resolve(resolved_value, context: nil)
            if resolved_value.acts_like?(:time)
              result = [:hour, :min, :sec].map { |v| padded_number(resolved_value.send(v)) }.join(':')
              result << format('.%09d', resolved_value.nsec) if resolved_value.nsec > 0
              result
            elsif PLAIN_VALUES.any? { |plain_value| resolved_value.is_a?(plain_value) }
              named_time_of_day(resolved_value.to_s)
            else
              resolved_value
            end
          end

          def clock_parts(text)
            hours, minutes, seconds, fraction = text.match(TIME_OF_DAY)&.captures
            return unless hours

            clock = [hours, minutes, seconds].map(&:to_i)
            return clock if clock == [24, 0, 0] && fraction.to_i == 0

            clock if clock[0] < 24 && clock[1] < 60 && clock[2] < 60
          end

          def valid?(value, _errors = [])
            !clock_parts(value).nil?
          end

          def example(_field)
            '14:23:50'
          end

          private

          def named_time_of_day(text)
            return text if text.length > DATE_PARSE_LIMIT || text.match?(TIME_OF_DAY) || !written_as_time?(text)

            parts = Date._parse(text.gsub(MERIDIEM) { |meridiem| meridiem.delete('.') }, limit: DATE_PARSE_LIMIT)
            return text unless parts.key?(:hour)

            [parts[:hour], parts[:min] || 0, parts[:sec] || 0].map { |part| padded_number(part) }.join(':')
          rescue ArgumentError
            text
          end

          def written_as_time?(text)
            return false if !text.match?(NAMED_TIME) || text.match?(LIST_OR_HASH)
            without_offset = text.sub(UTC_OFFSET, '')
            return false if without_offset.scan(CLOCK_TIME).size > 1 || without_offset.match?(TIME_RANGE)

            text.gsub(MERIDIEM, ' ').scan(/[[:alpha:]]+/).all? { |word| time_word?(word) }
          end

          def time_word?(word)
            DATE_WORDS.include?(word.downcase) || (word.length > 1 && !Date._parse("00:00 #{word}")[:offset].nil?)
          end

          def padded_number(value)
            value.to_s.rjust(2, '0')
          end
        end
      end
    end
  end
end

IPaaS::Connector::Types.register(IPaaS::Connector::Types::TimeOfDayType)
