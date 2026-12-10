module IPaaS
  module Connector
    module CoreExt
      module IsTrue
        TRUE_TEXT = /\A(?:true|t|yes|y|1)\Z/i
        FALSE_TEXT = /\A(?:false|f|no|n|0)\Z/i

        module ObjectMethods
          def is_true? # rubocop:disable Naming/PredicatePrefix
            IsTrue.convert(self)
          end
        end

        module_function

        def convert(value)
          case value
          when true, false then value
          when nil then false
          when Integer then from_integer(value)
          when String then from_text(value)
          else raise ArgumentError, "Can't convert type #{value.class.name} to boolean"
          end
        end

        def from_integer(number)
          case number
          when 1 then true
          when 0 then false
          else raise ArgumentError, "Can't convert number value #{number} to boolean"
          end
        end

        def from_text(text)
          return true if TRUE_TEXT.match?(text)
          return false if FALSE_TEXT.match?(text)
          raise ArgumentError, "Can't convert empty string to boolean" if text.blank?

          raise ArgumentError, "Can't convert string value #{text} to boolean"
        end
      end
    end
  end
end

Object.include(IPaaS::Connector::CoreExt::IsTrue::ObjectMethods)
