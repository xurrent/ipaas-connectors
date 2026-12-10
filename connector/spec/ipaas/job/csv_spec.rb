require 'spec_helper'

describe IPaaS::Job::Csv do
  describe '.parse' do
    context 'basic parse with a header' do
      subject(:result) { described_class.parse("name,city\nAlice,NYC\nBob,LA\n") }

      it 'returns the first row as the header array' do
        expect(result[:header]).to eq(%w[name city])
      end

      it 'returns data rows as positional string arrays' do
        expect(result[:rows]).to eq([%w[Alice NYC], %w[Bob LA]])
      end

      it 'is not truncated' do
        expect(result[:truncated]).to be(false)
      end
    end

    context 'quoted field with an embedded newline and comma' do
      subject(:result) { described_class.parse("a,b\n\"multi\nline, with comma\",2\n") }

      it 'keeps the quoted content as a single field' do
        expect(result[:rows]).to eq([["multi\nline, with comma", '2']])
      end

      it 'treats the two physical lines as one logical row' do
        expect(result[:rows][0][0]).to include("\n")
      end
    end

    context 'doubled quotes inside a quoted field' do
      subject(:result) { described_class.parse(%(a,b\n"she said ""hi""",2\n)) }

      it 'unescapes the doubled quotes' do
        expect(result[:rows]).to eq([['she said "hi"', '2']])
      end
    end

    context 'a header row with quoted embedded newlines and commas' do
      subject(:result) { described_class.parse(document) }

      let(:document) do
        <<~CSV
          "first
          name","home, town"
          Alice,NYC
        CSV
      end

      it 'keeps the embedded newline and comma inside the header cells' do
        expect(result[:header]).to eq(["first\nname", 'home, town'])
      end

      it 'reads the data row that follows the multi-line header' do
        expect(result[:rows]).to eq([%w[Alice NYC]])
      end
    end

    context 'ragged rows' do
      subject(:result) { described_class.parse("a,b,c\n1,2\n4,5,6,7\n") }

      it 'keeps a short row short' do
        expect(result[:rows][0]).to eq(%w[1 2])
      end

      it 'keeps a long row long' do
        expect(result[:rows][1]).to eq(%w[4 5 6 7])
      end
    end

    context 'empty fields' do
      subject(:result) { described_class.parse("a,\n1,\n,3\n") }

      it 'reports an empty header cell as an empty string, not nil' do
        expect(result[:header]).to eq(['a', ''])
      end

      it 'reports empty data cells as empty strings, not nil' do
        expect(result[:rows]).to eq([['1', ''], ['', '3']])
      end
    end

    context 'custom column separator' do
      subject(:result) { described_class.parse("a;b\n1,2;3\n", col_sep: ';') }

      it 'splits on the custom separator and leaves commas inert' do
        expect(result[:rows]).to eq([['1,2', '3']])
      end
    end

    context 'UTF-8 input with a byte-order mark' do
      subject(:result) { described_class.parse("\xEF\xBB\xBFname,city\nA,B\n".b) }

      it 'strips the byte-order mark from the first header cell' do
        expect(result[:header]).to eq(%w[name city])
      end

      it 'reports the source encoding as UTF-8' do
        expect(result[:source_encoding]).to eq('UTF-8')
      end

      it 'is not flagged as lossy' do
        expect(result[:lossy_encoding]).to be(false)
      end
    end

    context 'UTF-16LE input with a byte-order mark' do
      subject(:result) do
        utf16 = "\xFF\xFE".b + "name,city\nJoão,Ω\n".encode('UTF-16LE').b
        described_class.parse(utf16)
      end

      it 'decodes the header' do
        expect(result[:header]).to eq(%w[name city])
      end

      it 'decodes multibyte values' do
        expect(result[:rows]).to eq([%w[João Ω]])
      end

      it 'reports the source encoding as UTF-16LE' do
        expect(result[:source_encoding]).to eq('UTF-16LE')
      end

      it 'is not flagged as lossy' do
        expect(result[:lossy_encoding]).to be(false)
      end
    end

    context 'UTF-16BE input with a byte-order mark' do
      subject(:result) do
        utf16 = "\xFE\xFF".b + "name,city\nJoão,Ω\n".encode('UTF-16BE').b
        described_class.parse(utf16)
      end

      it 'decodes the header' do
        expect(result[:header]).to eq(%w[name city])
      end

      it 'decodes multibyte values' do
        expect(result[:rows]).to eq([%w[João Ω]])
      end

      it 'reports the source encoding as UTF-16BE' do
        expect(result[:source_encoding]).to eq('UTF-16BE')
      end

      it 'is not flagged as lossy' do
        expect(result[:lossy_encoding]).to be(false)
      end
    end

    context 'UTF-32LE input with a byte-order mark' do
      subject(:result) do
        utf32 = "\xFF\xFE\x00\x00".b + "name,city\nA,B\n".encode('UTF-32LE').b
        described_class.parse(utf32)
      end

      it 'decodes the header (not mis-detected as UTF-16LE)' do
        expect(result[:header]).to eq(%w[name city])
      end

      it 'reports the source encoding as UTF-32LE' do
        expect(result[:source_encoding]).to eq('UTF-32LE')
      end
    end

    context 'UTF-32BE input with a byte-order mark' do
      subject(:result) do
        utf32 = "\x00\x00\xFE\xFF".b + "name,city\nA,B\n".encode('UTF-32BE').b
        described_class.parse(utf32)
      end

      it 'decodes the header' do
        expect(result[:header]).to eq(%w[name city])
      end

      it 'reports the source encoding as UTF-32BE' do
        expect(result[:source_encoding]).to eq('UTF-32BE')
      end
    end

    context 'byte-order mark conflicting with declared_encoding' do
      subject(:result) do
        utf16 = "\xFF\xFE".b + "name,city\nJoão,Ω\n".encode('UTF-16LE').b
        described_class.parse(utf16, declared_encoding: 'UTF-8')
      end

      it 'lets the byte-order mark win over the declared encoding' do
        expect(result[:source_encoding]).to eq('UTF-16LE')
      end

      it 'decodes the content as UTF-16LE' do
        expect(result[:rows]).to eq([%w[João Ω]])
      end
    end

    context 'invalid bytes for the declared encoding' do
      subject(:result) { described_class.parse("a,b\n\x80x,2\n".b, declared_encoding: 'UTF-8') }

      it 'flags the transcode as lossy' do
        expect(result[:lossy_encoding]).to be(true)
      end

      it 'preserves the valid content around the replaced byte' do
        expect(result[:rows][0].last).to eq('2')
        expect(result[:rows][0].first).to end_with('x')
      end
    end

    context 'bytes without a UTF-8 mapping under a declared binary encoding' do
      subject(:result) { described_class.parse("a,b\ncaf\xE9,2\n".b, declared_encoding: 'ASCII-8BIT') }

      # Every byte is valid in ASCII-8BIT, so lossiness here comes from the
      # replacement during transcoding, not from invalid input bytes.
      it 'flags the transcode as lossy' do
        expect(result[:lossy_encoding]).to be(true)
      end

      it 'replaces only the unmappable byte' do
        expect(result[:rows]).to eq([['caf�', '2']])
      end
    end

    context 'valid UTF-8 input without a byte-order mark' do
      subject(:result) { described_class.parse("a,b\n1,2\n") }

      it 'reports the source encoding as UTF-8' do
        expect(result[:source_encoding]).to eq('UTF-8')
      end

      it 'is not flagged as lossy' do
        expect(result[:lossy_encoding]).to be(false)
      end
    end

    # Genuine multibyte UTF-8 without a BOM, so the valid_encoding? fast path
    # is exercised with content the ASCII-only fixtures cannot reach.
    context 'multibyte UTF-8 input without a byte-order mark' do
      subject(:result) { described_class.parse("prénom,ville\nÉlodie,Montréal\n") }

      it 'round-trips the multibyte header and values' do
        expect(result[:header]).to eq(%w[prénom ville])
        expect(result[:rows]).to eq([%w[Élodie Montréal]])
      end

      it 'is not flagged as lossy' do
        expect(result[:lossy_encoding]).to be(false)
      end
    end

    context 'empty input' do
      subject(:result) { described_class.parse('') }

      it 'returns an empty header' do
        expect(result[:header]).to eq([])
      end

      it 'returns no rows' do
        expect(result[:rows]).to eq([])
      end

      it 'is not truncated' do
        expect(result[:truncated]).to be(false)
      end
    end

    context 'headers disabled' do
      subject(:result) { described_class.parse("1,2\n3,4\n", headers: false) }

      it 'returns an empty header' do
        expect(result[:header]).to eq([])
      end

      it 'treats the first physical row as data' do
        expect(result[:rows]).to eq([%w[1 2], %w[3 4]])
      end
    end

    context 'row count exceeds the safety cap' do
      subject(:result) { described_class.parse("h\nrow1\nrow2\nrow3\nrow4\nrow5\n") }

      before { stub_const('IPaaS::Job::Csv::MAX_ROWS', 3) }

      it 'keeps exactly the cap of rows' do
        expect(result[:rows]).to eq([['row1'], ['row2'], ['row3']])
      end

      it 'flags the result as truncated' do
        expect(result[:truncated]).to be(true)
      end
    end

    context 'row count exactly equals the safety cap' do
      subject(:result) { described_class.parse("h\na\nb\nc\n") }

      before { stub_const('IPaaS::Job::Csv::MAX_ROWS', 3) }

      it 'keeps all rows' do
        expect(result[:rows]).to eq([['a'], ['b'], ['c']])
      end

      it 'is not truncated' do
        expect(result[:truncated]).to be(false)
      end
    end

    context 'a trailing blank line after exactly the safety cap of rows' do
      subject(:result) { described_class.parse("h\na\nb\nc\n\n") }

      before { stub_const('IPaaS::Job::Csv::MAX_ROWS', 3) }

      it 'keeps all rows' do
        expect(result[:rows]).to eq([['a'], ['b'], ['c']])
      end

      # The blank line is skipped, not peeked as an overflow row.
      it 'is not truncated' do
        expect(result[:truncated]).to be(false)
      end
    end

    context 'trailing lines after exactly the safety cap of rows' do
      before { stub_const('IPaaS::Job::Csv::MAX_ROWS', 3) }

      it 'is not truncated for a run of blank lines' do
        expect(described_class.parse("h\na\nb\nc\n\n\n")[:truncated]).to be(false)
      end

      # Windows and Excel exports are CRLF, and whether skip_blanks treats \r\n as blank
      # is the gem internal this no longer depends on.
      it 'is not truncated for a CRLF blank line' do
        expect(described_class.parse("h\r\na\r\nb\r\nc\r\n\r\n")[:truncated]).to be(false)
      end

      it 'is not truncated without a header row' do
        expect(described_class.parse("a\nb\nc\n\n", headers: false)[:truncated]).to be(false)
      end

      # Under-reporting truncation is invisible to the customer, so stopping at the first
      # blank line must not let a file with dropped rows look complete.
      it 'is truncated when blank lines separate the cap from a real row' do
        expect(described_class.parse("h\na\nb\nc\n\n\nd\n")[:truncated]).to be(true)
      end

      # csv counts a line holding whitespace or a lone separator as a row, not a blank.
      it 'is truncated for a whitespace-only line' do
        expect(described_class.parse("h\na\nb\nc\n \n")[:truncated]).to be(true)
      end

      it 'is truncated for a separator-only line' do
        expect(described_class.parse("h\na\nb\nc\n,\n")[:truncated]).to be(true)
      end
    end

    context 'blank lines within the data' do
      subject(:result) { described_class.parse("a,b\n1,2\n\n3,4\n") }

      it 'skips them instead of returning empty rows' do
        expect(result[:rows]).to eq([%w[1 2], %w[3 4]])
      end
    end

    context 'a malformed row beyond the safety cap' do
      before { stub_const('IPaaS::Job::Csv::MAX_ROWS', 3) }

      # The overflow row is never parsed as a kept row, so its defect must not
      # fail the already-complete truncated result.
      it 'returns the capped rows and flags truncation instead of raising' do
        result = described_class.parse(%(h\na\nb\nc\n"unclosed\n))
        expect(result[:rows]).to eq([['a'], ['b'], ['c']])
        expect(result[:truncated]).to be(true)
      end

      it 'still raises MalformedInput when the malformed row is within the cap' do
        expect { described_class.parse(%(h\na\n"unclosed\n)) }
          .to raise_error(IPaaS::Job::Csv::MalformedInput)
      end
    end

    context 'a field larger than the field-size backstop' do
      before { stub_const('IPaaS::Job::Csv::FIELD_SIZE_LIMIT', 5) }

      it 'raises MalformedInput' do
        oversized = %("#{'a' * 50}"\n)
        expect { described_class.parse(oversized) }
          .to raise_error(IPaaS::Job::Csv::MalformedInput, /Field size exceeded/)
      end

      it 'parses a field exactly at the limit' do
        expect(described_class.parse(%("#{'a' * 5}"\n), headers: false)[:rows]).to eq([['aaaaa']])
      end

      it 'flags truncation instead of raising when the oversized field is beyond the cap' do
        stub_const('IPaaS::Job::Csv::MAX_ROWS', 3)
        result = described_class.parse(%(h\na\nb\nc\n"#{'a' * 50}"\n))
        expect(result[:rows]).to eq([['a'], ['b'], ['c']])
        expect(result[:truncated]).to be(true)
      end
    end

    context 'rows wider than the column cap' do
      before { stub_const('IPaaS::Job::Csv::MAX_COLUMNS', 3) }

      it 'raises MalformedInput for a too-wide data row' do
        expect { described_class.parse("a,b\n1,2,3,4\n") }
          .to raise_error(IPaaS::Job::Csv::MalformedInput, /4 columns; the maximum is 3/)
      end

      it 'raises MalformedInput for a too-wide header row' do
        expect { described_class.parse("a,b,c,d\n1,2\n") }
          .to raise_error(IPaaS::Job::Csv::MalformedInput, /4 columns; the maximum is 3/)
      end

      it 'parses a row exactly at the cap' do
        expect(described_class.parse("a,b,c\n1,2,3\n")[:rows]).to eq([%w[1 2 3]])
      end

      # The row beyond MAX_ROWS is peeked for truncation detection but never
      # kept, so it must not be column-checked either.
      it 'does not column-check a too-wide row that is discarded past the row cap' do
        stub_const('IPaaS::Job::Csv::MAX_ROWS', 2)
        result = described_class.parse("h\na\nb\n1,2,3,4,5\n")
        expect(result[:rows]).to eq([['a'], ['b']])
        expect(result[:truncated]).to be(true)
      end
    end

    context 'invalid parse options' do
      it 'raises MalformedInput for an unknown declared_encoding' do
        expect { described_class.parse("a,b\n1,2\n", declared_encoding: 'NOPE') }
          .to raise_error(IPaaS::Job::Csv::MalformedInput)
      end

      it 'raises MalformedInput for a declared_encoding without a converter to UTF-8' do
        expect { described_class.parse("a,b\n1,2\n", declared_encoding: 'UTF-7') }
          .to raise_error(IPaaS::Job::Csv::MalformedInput)
      end

      it 'raises MalformedInput for a blank column separator' do
        expect { described_class.parse("a,b\n1,2\n", col_sep: '') }
          .to raise_error(IPaaS::Job::Csv::MalformedInput)
      end

      it 'raises MalformedInput for a multi-character quote character' do
        expect { described_class.parse("a,b\n1,2\n", quote_char: '""') }
          .to raise_error(IPaaS::Job::Csv::MalformedInput)
      end

      it 'raises MalformedInput for nil content' do
        expect { described_class.parse(nil) }
          .to raise_error(IPaaS::Job::Csv::MalformedInput)
      end

      it 'raises MalformedInput for non-string content' do
        expect { described_class.parse(42) }
          .to raise_error(IPaaS::Job::Csv::MalformedInput)
      end

      it 'validates declared_encoding even when a byte-order mark is present' do
        utf8_bom = "\xEF\xBB\xBFa,b\n1,2\n".b
        expect { described_class.parse(utf8_bom, declared_encoding: 'NOPE') }
          .to raise_error(IPaaS::Job::Csv::MalformedInput)
      end
    end

    context 'a realistic multi-line document with quotes, embedded newlines and empty cells' do
      subject(:result) { described_class.parse(document) }

      # A quoted field spanning two physical lines, a quoted comma, doubled
      # quotes, and a row of empty cells — all in one document.
      let(:document) do
        <<~CSV
          id,name,notes,city
          1,"Smith, John","Line one
          Line two",NYC
          2,"O""Brien","He said ""hi""",LA
          3,,,
        CSV
      end

      it 'reads the header' do
        expect(result[:header]).to eq(%w[id name notes city])
      end

      it 'keeps a quoted comma and a quoted embedded newline within one cell of one row' do
        expect(result[:rows][0]).to eq(['1', 'Smith, John', "Line one\nLine two", 'NYC'])
      end

      it 'unescapes doubled quotes in both fields of the next row' do
        expect(result[:rows][1]).to eq(['2', 'O"Brien', 'He said "hi"', 'LA'])
      end

      it 'reads a row of empty cells as empty strings' do
        expect(result[:rows][2]).to eq(['3', '', '', ''])
      end

      it 'reads exactly three data rows' do
        expect(result[:rows].length).to eq(3)
      end

      it 'is not truncated' do
        expect(result[:truncated]).to be(false)
      end
    end

    context 'output shape' do
      subject(:result) { described_class.parse("a,b\n1,2\n") }

      it 'returns exactly the five contract keys' do
        expect(result.keys).to eq([:header, :rows, :truncated, :source_encoding, :lossy_encoding])
      end

      it 'reports the source encoding as a string' do
        expect(result[:source_encoding]).to eq('UTF-8')
      end
    end
  end

  describe '.compose' do
    def compose(labels, lines, **)
      described_class.compose(labels, lines, **)
    end

    def invalid_lines
      raise_error(described_class::MalformedInput, described_class::INVALID_LINES)
    end

    def invalid_line(number, problem)
      raise_error(described_class::MalformedInput, "Invalid CSV data lines: line #{number} #{problem}")
    end

    context 'with the reference outputs' do
      let(:fixtures) { File.expand_path('../../fixtures/csv/compose', __dir__) }
      let(:source) { JSON.parse(File.read(File.join(fixtures, 'source.json')))['rows'] }
      let(:names) { ['case', 'value', 'number', 'flag', 'list', 'obj', 'ID ', 'a,b "x"', 'today', 'now'] }

      def reference_bytes(file)
        File.binread(File.join(fixtures, file))
      end

      def probe_values(row)
        text = ->(key) { row[key].nil? ? '' : row[key].to_s }
        %w[case value number flag list].map { |key| text.call(key) } + [row['obj'], nil, nil, '2026-11-27']
      end

      def probe_lines(file, extra = [])
        nows = reference_bytes(file).scan(/\d{4}-\d\d-\d\dT[\d:.]+-08:00/)
        source.each_with_index.map do |row, index|
          (probe_values(row) + [nows[index]] + extra).each_with_index.to_h do |value, column|
            ["column_#{column}", value]
          end
        end
      end

      it 'writes the reference bytes with a comma and a header' do
        csv = compose(names.join("\n"), probe_lines('comma_header.csv'))
        expect(csv.b).to eq(reference_bytes('comma_header.csv'))
      end

      it 'writes the reference bytes with a semicolon and force quotes' do
        lines = probe_lines('semicolon_force_quotes.csv')
        csv = compose(names.join("\n"), lines, col_sep: ';', force_quotes: true)
        expect(csv.b).to eq(reference_bytes('semicolon_force_quotes.csv'))
      end

      it 'writes the reference bytes with a tab and no header' do
        csv = compose(names.join("\n"), probe_lines('tab_no_header.csv'), header: false, col_sep: "\t")
        expect(csv.b).to eq(reference_bytes('tab_no_header.csv'))
      end

      it 'writes the reference bytes with a custom separator and duplicate names' do
        labels = (names + [' lead', 'dup', 'dup']).join("\n")
        lines = probe_lines('custom_pipes_duplicates.csv', %w[L D1 D2])
        expect(compose(labels, lines, col_sep: '||').b).to eq(reference_bytes('custom_pipes_duplicates.csv'))
      end
    end

    context 'with column names' do
      it 'trims names and drops blank and whitespace-only lines' do
        expect(compose("a\n\nb\n   \r\nc ", [])).to eq("a,b,c\n")
      end

      it 'splits names on a lone carriage return too' do
        expect(compose("a\rb", [])).to eq("a,b\n")
      end

      it 'writes names in another encoding as UTF-8' do
        expect(compose('Größe'.encode('ISO-8859-1'), [])).to eq("Größe\n")
      end

      it 'splits and writes names in UTF-16 as UTF-8' do
        expect(compose("Größe\r\nb\n c ".encode('UTF-16LE'), [])).to eq("Größe,b,c\n")
      end

      it 'fails without a column name' do
        expect { compose(" \n", []) }.to raise_error(described_class::MalformedInput, described_class::NO_COLUMNS)
      end

      it 'fails for a name with bytes that are not text' do
        expect { compose("M\xFCller".b, []) }
          .to raise_error(described_class::MalformedInput, /\ACould not compose the CSV: /)
      end

      it 'fails for names cut in the middle of a UTF-16 character' do
        expect { compose('ab'.encode('UTF-16LE').b.chop.force_encoding('UTF-16LE'), []) }
          .to raise_error(described_class::MalformedInput, /\ACould not compose the CSV: /)
      end

      it 'gives column_0 to the first name' do
        expect(compose("x\ny", [{ 'column_1' => 'b', 'column_0' => 'a' }])).to eq("x,y\na,b\n")
      end
    end

    context 'with the source lines' do
      it 'reads symbol keys' do
        expect(compose('x', [{ 'column_0' => 'a' }.symbolize_keys])).to eq("x\na\n")
      end

      it 'writes the header only for nil' do
        expect(compose('x', nil)).to eq("x\n")
      end

      it 'writes the header only for an empty list' do
        expect(compose('x', [])).to eq("x\n")
      end

      it 'writes an empty string with the header off and no lines' do
        expect(compose('x', [], header: false)).to eq('')
      end

      it 'fails for something other than a list' do
        expect { compose('x', 'abc') }.to invalid_lines
      end

      it 'fails for a blank text line and an empty list line, naming the line' do
        expect { compose('x', ['']) }.to invalid_line(1, 'is empty text')
        expect { compose('x', [" \n"]) }.to invalid_line(1, 'is empty text')
        expect { compose('x', [[]]) }.to invalid_line(1, 'is an empty list')
      end

      it 'fails for a text, list or number line, naming the line' do
        expect { compose('x', ['abc']) }.to invalid_line(1, 'is text, not an object')
        expect { compose('x', [[{ 'column_0' => 1 }]]) }.to invalid_line(1, 'is a list, not an object')
        expect { compose('x', [7]) }.to invalid_line(1, 'is not an object')
        expect { compose('x', [true]) }.to invalid_line(1, 'is not an object')
      end

      it 'fails for a text line whose bytes are not text, naming the line' do
        expect { compose('x', ["M\xFCller"]) }.to invalid_line(1, 'is text, not an object')
      end

      it 'counts lines from 1 in the order given, skipped nil and false lines included' do
        lines = [nil, { 'column_0' => 'a' }, false, { 'name' => 'x' }]
        expect { compose('x', lines) }.to invalid_line(4, "contains an invalid key 'name'")
      end

      it 'skips nil and false lines' do
        expect(compose("a\nb", [{ 'column_0' => 'p', 'column_1' => 'y' }, nil, false, { 'column_0' => 'q' }]))
          .to eq("a,b\np,y\nq,\n")
      end

      it 'fails for a line keyed by the column names, naming the first such key' do
        expect { compose("ID\nSubject", [{ 'ID' => 1, 'Subject' => 'Printer' }]) }
          .to invalid_line(1, "contains an invalid key 'ID'")
      end

      it 'fails for a line with one key that is not column_N, naming the key' do
        expect { compose("a\nb", [{ 'column_0' => 1, 'colum_1' => 2 }]) }
          .to invalid_line(1, "contains an invalid key 'colum_1'")
      end

      it 'fails for a symbol key that is not column_N, naming the key' do
        expect { compose('a', [{ name: 'x' }]) }.to invalid_line(1, "contains an invalid key 'name'")
      end

      it 'fails for a key that only looks like column_N, naming the key' do
        (%w[column_00 column_01 column_1x xcolumn_1 COLUMN_1] << "column_1\n").each do |key|
          expect { compose("a\nb", [{ 'column_0' => 1, key => 2 }]) }
            .to invalid_line(1, "contains an invalid key '#{key}'")
        end
      end

      it 'ignores a column_N past the last name' do
        expect(compose('a', [{ 'column_0' => 1, 'column_7' => 2 }])).to eq("a\n1\n")
      end

      it 'fails for a cell holding a list, naming the line and the column' do
        expect { compose('x', [{ 'column_0' => [1, 'b'] }]) }.to invalid_line(1, "contains a list value in 'column_0'")
        lines = [{ 'column_0' => 'a' }, { 'column_0' => 'b', 'column_1' => [] }]
        expect { compose("a\nb", lines) }.to invalid_line(2, "contains a list value in 'column_1'")
      end
    end

    context 'with values' do
      it 'writes nil and an unmapped column as an empty field, and an empty string as ""' do
        expect(compose("a\nb\nc", [{ 'column_0' => nil, 'column_1' => '' }])).to eq(%(a,b,c\n,"",\n))
      end

      it 'prints floats, big numbers and booleans as Ruby does' do
        line = { 'column_0' => 1.0e-5, 'column_1' => 0.1 + 0.2, 'column_2' => 10_000_000_000_000_000_000.0,
                 'column_3' => true, 'column_4' => 12_345_678_901_234_567_890, }
        expect(compose("a\nb\nc\nd\ne", [line]))
          .to eq("a,b,c,d,e\n1.0e-05,0.30000000000000004,1.0e+19,true,12345678901234567890\n")
      end

      it 'prints a symbol as its name' do
        expect(compose('x', [{ 'column_0' => :open }])).to eq("x\nopen\n")
      end

      it 'prints any other object as its text' do
        expect(compose('x', [{ 'column_0' => (1..3) }])).to eq("x\n1..3\n")
      end

      it 'writes JSON text that is not an encrypted secret as it is' do
        expect(compose('a', [{ 'column_0' => '{"key":"x"}' }])).to eq(%(a\n"{""key"":""x""}"\n))
      end

      it 'prints a hash as Ruby 3.3 does, with string keys' do
        lines = [{ 'column_0' => { 'a' => [1, nil, { b: 2.5 }], 1 => :c } }]
        expect(compose('x', lines)).to eq(%(x\n"{""a""=>[1, nil, {""b""=>2.5}], ""1""=>""c""}"\n))
      end

      it 'prints times, dates and text inside a hash as a cell would' do
        time = Time.new(2026, 11, 27, 4, 53, 58.744352r, '-08:00')
        hash = { 'at' => time, 'on' => Date.new(2026, 12, 4), 'by' => 'Müller'.encode('ISO-8859-1') }
        lines = [{ 'column_0' => hash }]
        expect(compose('x', lines))
          .to eq(%(x\n"{""at""=>""2026-11-27T12:53:58.744352+00:00"", ""on""=>""2026-12-04"", ""by""=>""Müller""}"\n))
      end

      it 'prints times in UTC with six digits and a +00:00 offset, and dates as ISO 8601' do
        time = Time.new(2026, 11, 27, 4, 53, 58.744352r, '-08:00')
        date_time = DateTime.new(2026, 11, 27, 4, 53, 58, '-08:00')
        expect(compose("t\nd\ndt", [{ 'column_0' => time, 'column_1' => Date.new(2026, 11, 27),
                                      'column_2' => date_time, }]))
          .to eq("t,d,dt\n2026-11-27T12:53:58.744352+00:00,2026-11-27,2026-11-27T12:53:58.000000+00:00\n")
      end

      it 'prints a time already in UTC with +00:00, never Z' do
        lines = [{ 'column_0' => Time.utc(2026, 12, 9, 4, 30), 'column_1' => '2026-12-09T10:00:00+05:30'.to_datetime }]
        expect(compose("u\nd", lines)).to eq("u,d\n2026-12-09T04:30:00.000000+00:00,2026-12-09T04:30:00.000000+00:00\n")
      end

      it 'keeps the zone a formula chose, and prints a UTC zone with +00:00' do
        at = Time.utc(2026, 11, 27, 12, 53, 58.744352r)
        lines = [{ 'column_0' => at.in_time_zone('Asia/Kolkata'), 'column_1' => at.in_time_zone('UTC'),
                   'column_2' => at.in_time_zone('Europe/London'), }]
        expect(compose("k\nu\nl", lines))
          .to eq("k,u,l\n2026-11-27T18:23:58.744352+05:30,2026-11-27T12:53:58.744352+00:00," \
                 "2026-11-27T12:53:58.744352+00:00\n")
      end

      it 'leaves the time it was given in its own zone' do
        time = Time.new(2026, 11, 27, 4, 53, 58, '-08:00')
        compose('t', [{ 'column_0' => time }])

        expect(time.utc_offset).to eq(-8 * 3600)
      end

      it 'writes ISO-8859-1 and Windows-1252 values side by side as UTF-8' do
        line = { 'column_0' => 'Müller'.encode('ISO-8859-1'), 'column_1' => 'Preis 5 €'.encode('Windows-1252') }
        csv = compose("a\nb", [line])
        expect(csv).to eq("a,b\nMüller,Preis 5 €\n")
        expect(csv.encoding).to eq(Encoding::UTF_8)
      end

      it 'writes UTF-16 and UTF-32 text as UTF-8, also as a hash key or value' do
        line = { 'column_0' => 'Müller'.encode('UTF-16LE'), 'column_1' => 'Größe'.encode('UTF-32'),
                 'column_2' => { 'Größe'.encode('UTF-16BE') => 'Müller'.encode('UTF-16') }, }
        expect(compose("a\nb\nc", [line])).to eq(%(a,b,c\nMüller,Größe,"{""Größe""=>""Müller""}"\n))
      end

      it 'names the column when a value has bytes that are not text' do
        expect { compose("a\nb", [{ 'column_1' => "\xFC".b }]) }
          .to raise_error(described_class::MalformedInput,
                          "Error calculating input for field 'column_1': invalid byte sequence in ASCII-8BIT")
      end

      it 'names the column when a hash holds bytes that are not text' do
        expect { compose('a', [{ 'column_0' => { 'k' => "\xFC".b } }]) }
          .to raise_error(described_class::MalformedInput,
                          "Error calculating input for field 'column_0': invalid byte sequence in ASCII-8BIT")
      end

      it 'names the column when a hash holds text that is not valid UTF-8' do
        expect { compose('a', [{ 'column_0' => { 'k' => "\xFC".dup.force_encoding(Encoding::UTF_8) } }]) }
          .to raise_error(described_class::MalformedInput,
                          "Error calculating input for field 'column_0': invalid byte sequence in UTF-8")
      end

      it 'names the column when a value has no conversion to UTF-8' do
        expect { compose('a', [{ 'column_0' => 'ab'.dup.force_encoding(Encoding::UTF_7) }]) }
          .to raise_error(described_class::MalformedInput,
                          "Error calculating input for field 'column_0': code converter not found (UTF-7 to UTF-8)")
      end

      it 'refuses a secret, also inside a hash, as a hash key or as its encrypted text' do
        secret = IPaaS::Encryption::SecretString.new('ciphertext')
        credential = IPaaS::Encryption::HashedCredential.new(salt: nil, hash: nil)
        encrypted = make_secret_string('pw').encrypted
        [secret, IPaaS::Encryption::SecretString.new(nil), { 'k' => secret }, { secret => 1 }, credential,
         encrypted, { 'k' => encrypted },].each do |value|
          expect { compose("a\nb", [{ 'column_1' => value }]) }
            .to raise_error(described_class::MalformedInput,
                            "Error calculating input for field 'column_1': #{described_class::SECRET_VALUE}")
        end
      end
    end

    context 'with many lines' do
      it 'writes as many lines as the limit' do
        lines = Array.new(described_class::MAX_LINES) { { 'column_0' => 'y' } }
        expect(compose('x', lines).count("\n")).to eq(described_class::MAX_LINES + 1)
      end

      it 'refuses one line more than the limit before reading any line' do
        expect { compose('x', Array.new(described_class::MAX_LINES + 1, 'not a line')) }
          .to raise_error(described_class::MalformedInput,
                          'The CSV contains more rows than the maximum supported limit (100,000).')
      end
    end

    context 'with a separator outside ASCII' do
      it 'writes it between the fields' do
        expect([compose("a\nb", [{ 'column_0' => 'x§y', 'column_1' => 'z' }], col_sep: '§'),
                compose("a\nb", [{ 'column_0' => 'x', 'column_1' => 'y' }], col_sep: '😀'),])
          .to eq(["a§b\n\"x§y\"§z\n", "a😀b\nx😀y\n"])
      end
    end

    context 'with a separator the writer cannot use' do
      it 'fails naming the writer error' do
        expect { compose('a', [{ 'column_0' => 'x' }], col_sep: "\xFF".b) }
          .to raise_error(described_class::MalformedInput,
                          /\ACould not compose the CSV: "\\xFF" from ASCII-8BIT to UTF-8/)
      end
    end
  end

  describe '.col_sep' do
    it 'maps each option id to its character' do
      expect(%w[comma space tab colon semicolon pipe].map { |id| described_class.col_sep(id) })
        .to eq([',', ' ', "\t", ':', ';', '|'])
    end

    it 'uses any other text as the separator itself' do
      expect([';', '||', 'tabs'].map { |text| described_class.col_sep(text) }).to eq([';', '||', 'tabs'])
    end

    it 'falls back to a comma for an empty or missing separator' do
      expect([described_class.col_sep(''), described_class.col_sep(nil)]).to eq([',', ','])
    end
  end
end
