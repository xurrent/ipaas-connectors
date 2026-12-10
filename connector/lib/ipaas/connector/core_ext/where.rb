module IPaaS
  module Connector
    module CoreExt
      module Where
        OPERATOR = / *[><=!]=? *\Z/
        NIL_REFUSING_OPERATORS = IPaaS.make_shareable(%w[> >= < <= include? match?])
        DIGITS_LINE = /^\d+$/
        NON_DIGIT = /\D/
        COMPARISONS = IPaaS.make_shareable({
          '==' => ->(left, right) { left == right },
          '!=' => ->(left, right) { left != right },
          '>' => ->(left, right) { left > right },
          '>=' => ->(left, right) { left >= right },
          '<' => ->(left, right) { left < right },
          '<=' => ->(left, right) { left <= right },
          'include?' => ->(list, value) { list.include?(value) },
          'match?' => ->(text, pattern) { text.match?(pattern) },
        })

        Condition = Data.define(:key, :path, :operator, :value) do
          def name
            path.join('.')
          end
        end

        module ArrayMethods
          def where(conditions = {})
            Where.filter(self, conditions)
          end
        end

        module_function

        def filter(list, conditions)
          return [] unless list.first.is_a?(Hash)

          parsed = conditions.blank? ? [] : conditions.map { |key, value| parse(key, value) }
          list.select { |item| parsed.all? { |condition| match?(condition, item) } }
        end

        def parse(key, value)
          match = OPERATOR.match(key.to_s)
          path = (match ? match.pre_match : key.to_s).split('.').map(&:strip).compact_blank
          path = path.map(&:to_sym) if key.is_a?(Symbol)
          operator = match ? match[0].strip : implied_operator(value)
          Condition.new(key: key, path: path, operator: operator, value: value)
        end

        def implied_operator(value)
          case value
          when Array, Range then 'include?'
          when Regexp then 'match?'
          else '=='
          end
        end

        def match?(condition, item)
          comparison = COMPARISONS.fetch(condition.operator) do
            raise ArgumentError, "Unknown operator '#{condition.operator}' in '#{condition.key}'"
          end
          comparison.call(*operands(condition, read(item, condition.path)))
        end

        def operands(condition, field)
          left, right = condition.operator == 'include?' ? [condition.value, field] : [field, condition.value]
          if NIL_REFUSING_OPERATORS.include?(condition.operator)
            raise ArgumentError, "The '#{condition.name}' is nil" if left.nil?
            raise ArgumentError, "Can't compare '#{condition.name}' with nil" if right.nil?
          end
          coerce(left, right)
        end

        def coerce(left, right)
          if left.is_a?(Numeric) && number_text?(right)
            [left, to_number(right)]
          elsif right.is_a?(Numeric) && number_text?(left)
            [to_number(left), right]
          else
            [left, right]
          end
        end

        def number_text?(value)
          return false unless value.is_a?(String) && value.present?

          DIGITS_LINE.match?(value) || Float(value, exception: false).present?
        end

        def to_number(text)
          NON_DIGIT.match?(text) ? text.to_f : text.to_i
        end

        def read(item, path)
          path.reduce(item) { |value, key| value.nil? ? nil : value[key] }
        end
      end
    end
  end
end

Array.include(IPaaS::Connector::CoreExt::Where::ArrayMethods)
