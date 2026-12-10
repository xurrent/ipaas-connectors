require 'csv'
require 'stringio'

module IPaaS
  module Job
    # Parses in-memory CSV content into positional row arrays, and composes CSV
    # text from lines, for connector +run+ blocks. Exposed to connector procs as
    # the ProcSafe helpers +parse_csv+, +compose_csv+ and +csv_column_names+; the
    # pure logic lives in the class-level +parse+, +compose+ and +column_names+.
    #
    # The input is normalised to UTF-8 first, rows are returned as arrays (not
    # hashes) so a wide file does not repeat column keys on every row, blank
    # lines are skipped, the retained row count is capped at MAX_ROWS (a file
    # with more rows returns the first MAX_ROWS with truncated: true), and
    # rows wider than MAX_COLUMNS fail the parse; total memory stays
    # proportional to the already-bounded input. Compose refuses more than
    # MAX_LINES lines before it builds a row.
    module Csv
      extend IPaaS::Connector::Common::ProcRules::ProcSafe

      proc_safe :parse_csv, :compose_csv, :csv_column_names

      CONNECTOR_UUID = '019f1ece-63b0-789a-b7e7-f91dc56619c5'.freeze

      SEPARATORS = IPaaS.make_shareable({
        'comma' => ',',
        'space' => ' ',
        'tab' => "\t",
        'colon' => ':',
        'semicolon' => ';',
        'pipe' => '|',
      })
      COLUMN_KEY = /\Acolumn_(?:0|[1-9]\d*)\z/
      INVALID_LINES = 'Invalid CSV data lines.'.freeze
      INVALID_LINE = 'Invalid CSV data lines: line %<number>d %<problem>s'.freeze
      NO_COLUMNS = 'Please configure at least one CSV column.'.freeze
      TIME_FORMAT = '%Y-%m-%dT%H:%M:%S.%6N%:z'.freeze
      SECRET_VALUE = "a secret can't be written into a CSV".freeze
      MAX_LINES = 100_000
      TOO_MANY_LINES =
        "The CSV contains more rows than the maximum supported limit (#{MAX_LINES.to_fs(:delimited)}).".freeze

      # The classic Excel row limit (2^16). A conservative starting cap; revisit
      # on customer feedback. truncated flags a hit.
      MAX_ROWS = 65_536
      # Bounds object amplification from a pathological oversized field.
      FIELD_SIZE_LIMIT = 8 * 1024 * 1024
      # Excel's column limit. Bounds object amplification from a row of many tiny
      # fields, which FIELD_SIZE_LIMIT cannot catch. A wider row almost always
      # means a wrong col_sep, so it fails the job instead of truncating.
      MAX_COLUMNS = 16_384

      # Byte-order marks, longest first so a 4-byte UTF-32 BOM is not shadowed by
      # a matching 2-byte UTF-16 prefix (UTF-32LE FF FE 00 00 vs UTF-16LE FF FE).
      BOMS = IPaaS.make_shareable([
        ["\x00\x00\xFE\xFF".b, Encoding::UTF_32BE],
        ["\xFF\xFE\x00\x00".b, Encoding::UTF_32LE],
        ["\xEF\xBB\xBF".b,     Encoding::UTF_8],
        ["\xFF\xFE".b,         Encoding::UTF_16LE],
        ["\xFE\xFF".b,         Encoding::UTF_16BE],
      ])

      # Raised when the input cannot be parsed or composed as CSV, or when the
      # options (encoding, delimiter, quote char) are invalid.
      class MalformedInput < IPaaS::Error; end
      class SecretValue < StandardError; end

      # ProcSafe helper for connector +run+ blocks. Fails the job with a clear
      # message when the content or options cannot be parsed.
      # @param content [String] raw CSV bytes or text in any encoding
      # @param headers [Boolean, nil] treat the first row as a header row (default true)
      # @param col_sep [String, nil] field delimiter (default +,+)
      # @param quote_char [String, nil] quote character (default +"+)
      # @param declared_encoding [String, nil] fallback used only when no BOM
      # @return [Hash] the five-key output contract
      def parse_csv(content, headers: nil, col_sep: nil, quote_char: nil, declared_encoding: nil)
        # A designer mapping can resolve an optional input to nil; drop those so
        # the parse defaults apply instead of nil acting as an explicit value.
        options = {
          headers: headers,
          col_sep: col_sep,
          quote_char: quote_char,
          declared_encoding: declared_encoding,
        }.compact
        IPaaS::Job::Csv.parse(content, **options)
      rescue IPaaS::Job::Csv::MalformedInput => e
        fail_job!("Could not parse the CSV: #{e.message}")
      end

      def compose_csv(column_labels, lines, create_header_line: true, column_separator: nil, force_quotes: false)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        csv = IPaaS::Job::Csv.compose(column_labels, lines, header: create_header_line != false,
                                                            col_sep: IPaaS::Job::Csv.col_sep(column_separator),
                                                            force_quotes: force_quotes == true)
        log_composed_csv(csv, Array(lines).size, IPaaS::Job::Csv.column_names(column_labels).size, started)
        csv
      rescue IPaaS::Job::Csv::MalformedInput => e
        fail_job!(e.message)
      end

      def log_composed_csv(csv, rows, columns, started)
        elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
        log('Composed a CSV of %<rows>d rows and %<columns>d columns, %<bytes>d bytes, in %<ms>d ms',
            { rows: rows, columns: columns, bytes: csv.bytesize, ms: elapsed_ms })
      end

      def csv_column_names(column_labels)
        IPaaS::Job::Csv.column_names(column_labels)
      end

      class << self
        def column_names(column_labels)
          text = column_labels.to_s
          text = utf8_text(text) unless text.encoding.ascii_compatible?
          text.split(/\r\n|\r|\n/).map(&:strip).reject(&:empty?)
        end

        def col_sep(column_separator)
          text = column_separator.to_s
          SEPARATORS.fetch(text) { text.empty? ? ',' : text }
        end

        def compose(column_labels, lines, header: true, col_sep: ',', force_quotes: false)
          names = column_names(column_labels)
          raise MalformedInput, NO_COLUMNS if names.empty?

          rows = composed_rows(lines, names.size)
          CSV.generate(col_sep: col_sep, force_quotes: force_quotes, encoding: Encoding::UTF_8) do |csv|
            csv << names.map { |name| utf8_text(name) } if header
            rows.each { |row| csv << row }
          end
        rescue EncodingError, ArgumentError => e
          raise MalformedInput, "Could not compose the CSV: #{e.message}"
        end

        # Pure parse: returns the output contract or raises MalformedInput.
        # @return [Hash] with keys :header, :rows, :truncated, :source_encoding,
        #   :lossy_encoding
        def parse(content, headers: true, col_sep: ',', quote_char: '"', declared_encoding: nil)
          raise MalformedInput, 'content must be a string' unless content.is_a?(String)

          utf8, source_encoding, lossy = normalize_encoding(content, declared_encoding)
          csv = build_csv(utf8, col_sep, quote_char)
          # Empty array (not nil) when there is no header row, so the array
          # output field maps cleanly instead of coercing nil into [nil].
          header = headers ? (csv.shift || []) : []
          check_columns!(header)
          rows, truncated = read_capped_rows(csv)
          build_output(header, rows, truncated, source_encoding, lossy)
        rescue CSV::MalformedCSVError, ArgumentError, Encoding::ConverterNotFoundError => e
          raise MalformedInput, e.message
        end

        private

        def composed_rows(lines, width)
          return [] if lines.nil?
          raise MalformedInput, INVALID_LINES unless lines.is_a?(Array)
          raise MalformedInput, TOO_MANY_LINES if lines.size > MAX_LINES

          lines.each_with_index.filter_map { |line, index| composed_row(line, index + 1, width) if line }
        end

        def composed_row(line, number, width)
          problem = line_problem(line)
          raise MalformedInput, invalid_line(number, problem) if problem

          Array.new(width) do |index|
            cell(line.fetch("column_#{index}") { line[:"column_#{index}"] }, number, index)
          end
        end

        def line_problem(line)
          return not_an_object(line) unless line.is_a?(Hash)

          line.each_key { |key| return "contains an invalid key '#{key}'" unless COLUMN_KEY.match?(key.to_s) }
          nil
        end

        def not_an_object(line)
          case line
          when String then blank_text?(line) ? 'is empty text' : 'is text, not an object'
          when Array then line.empty? ? 'is an empty list' : 'is a list, not an object'
          else 'is not an object'
          end
        end

        def blank_text?(text)
          text.valid_encoding? && text.blank?
        end

        def invalid_line(number, problem)
          format(INVALID_LINE, number: number, problem: problem)
        end

        def cell(value, number, index)
          case value
          when nil, Numeric, true, false then value
          when Array then raise MalformedInput, invalid_line(number, "contains a list value in 'column_#{index}'")
          when Hash then ruby33_inspect(value)
          else object_text(value)
          end
        rescue SecretValue
          raise MalformedInput, cell_error(index, SECRET_VALUE)
        rescue EncodingError, ArgumentError => e
          raise MalformedInput, cell_error(index, e.message)
        end

        def object_text(value)
          refuse_secret(value)
          case value
          when String then utf8_text(value)
          when Symbol then value.to_s
          else time_or_date_text(value) || utf8_text(value.to_s)
          end
        end

        def ruby33_inspect(value)
          case value
          when Hash then "{#{value.map { |key, item| pair_inspect(key, item) }.join(', ')}}"
          when Array then "[#{value.map { |item| ruby33_inspect(item) }.join(', ')}]"
          else scalar_inspect(value)
          end
        end

        def pair_inspect(key, item)
          refuse_secret(key)
          "#{ruby33_inspect(key.to_s)}=>#{ruby33_inspect(item)}"
        end

        def scalar_inspect(value)
          refuse_secret(value)
          return utf8_text(value.to_s).inspect if value.is_a?(String) || value.is_a?(Symbol)

          time_or_date_text(value)&.inspect || value.inspect
        end

        def refuse_secret(value)
          raise SecretValue if secret?(value)
        end

        def secret?(value)
          case value
          when IPaaS::Encryption::SecretString, IPaaS::Encryption::HashedCredential then true
          when String
            text = utf8_text(value)
            text.start_with?('{') && IPaaS::Connector::Types::SecretStringType.valid?(text)
          else false
          end
        end

        def time_or_date_text(value)
          return value.strftime(TIME_FORMAT) if value.is_a?(ActiveSupport::TimeWithZone)
          return value.to_time.getutc.strftime(TIME_FORMAT) if value.is_a?(Time) || value.is_a?(DateTime)

          value.iso8601 if value.is_a?(Date)
        end

        def utf8_text(value)
          return value if value.encoding == Encoding::UTF_8 && value.valid_encoding?

          if [Encoding::BINARY, Encoding::UTF_8].include?(value.encoding)
            as_utf8 = value.dup.force_encoding(Encoding::UTF_8)
            return as_utf8 if as_utf8.valid_encoding?

            raise ArgumentError, "invalid byte sequence in #{value.encoding}"
          end
          value.encode(Encoding::UTF_8)
        end

        def cell_error(index, message)
          "Error calculating input for field 'column_#{index}': #{message}"
        end

        def build_csv(utf8, col_sep, quote_char)
          CSV.new(
            StringIO.new(utf8),
            col_sep: col_sep,
            quote_char: quote_char,
            headers: false,          # keep rows as plain arrays, not CSV::Row
            liberal_parsing: true,   # tolerate stray quotes rather than raising
            nil_value: '',           # empty fields are "" not nil (contract: all strings)
            max_field_size: FIELD_SIZE_LIMIT,
            skip_blanks: true        # else a blank trailing line trips a false-positive truncated
          )
        end

        # On reaching the cap, reads one row past it and discards it, which leaves csv
        # spent: nothing may read from it after this returns.
        # @return [Array(Array, Boolean)] rows, truncated?
        def read_capped_rows(csv)
          rows = []
          while rows.length < MAX_ROWS
            row = csv.shift
            return [rows, false] unless row

            check_columns!(row)
            rows << row
          end
          [rows, overflow_row?(csv)]
        end

        # Asks for a row rather than for eof?: csv 3.3.6 reimplemented eof? as a raw
        # end-of-string test, so a trailing blank line began reporting truncated.
        # The row is discarded, so a malformed or oversized one must not fail an
        # already-complete result; a parse failure still means there is more data.
        def overflow_row?(csv)
          !csv.shift.nil?
        rescue CSV::MalformedCSVError
          true
        end

        def check_columns!(row)
          return if row.length <= MAX_COLUMNS

          raise MalformedInput,
                "Row has #{row.length} columns; the maximum is #{MAX_COLUMNS}. Check the col_sep option."
        end

        def build_output(header, rows, truncated, source_encoding, lossy)
          {
            header: header,
            rows: rows,
            truncated: truncated,
            source_encoding: source_encoding.to_s,
            lossy_encoding: lossy,
          }
        end

        # Normalises to UTF-8; a BOM wins over +declared_encoding+ and is stripped.
        # @return [Array(String, Encoding, Boolean)] utf8 text, source encoding, lossy?
        def normalize_encoding(content, declared_encoding)
          bytes = content.b
          # Resolve declared_encoding even when a BOM overrides it, so an invalid
          # value fails consistently instead of being ignored on BOM-prefixed input.
          declared = Encoding.find(declared_encoding || 'UTF-8')
          _, bom_encoding = BOMS.find { |bom, _| bytes.start_with?(bom) }
          source = bom_encoding || declared

          utf8, lossy = transcode_to_utf8(bytes.force_encoding(source))
          [utf8.delete_prefix("\uFEFF"), source, lossy]
        end

        # Strict conversion first, so lossy reflects every replacement: invalid
        # byte sequences and characters with no UTF-8 mapping alike.
        def transcode_to_utf8(text)
          if text.encoding == Encoding::UTF_8
            # Same-encoding encode does not validate, so check explicitly.
            return [text, false] if text.valid_encoding?
          else
            begin
              return [text.encode(Encoding::UTF_8), false]
            rescue Encoding::InvalidByteSequenceError, Encoding::UndefinedConversionError
              # fall through to the replacing conversion below
            end
          end
          [text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace), true]
        end
      end
    end
  end
end

IPaaS::Job::Context.extension(IPaaS::Job::Csv)
