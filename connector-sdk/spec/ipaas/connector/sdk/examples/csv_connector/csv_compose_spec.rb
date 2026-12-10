require 'spec_helper'

describe 'Compose CSV', :action do
  let(:action_template_id) { '01a2302a-6d21-727b-8506-dbdba7fd2e81' }

  def fresh_action(input)
    remove_instance_variable(:@action) if defined?(@action)
    action(input)
  end

  describe 'input_schema' do
    it 'has the six inputs with their labels and defaults' do
      fields = action_template.input_schema.fields.to_h { |field| [field.id, [field.label, field.type, field.default]] }
      expect(fields).to eq(
        column_labels: ['CSV column names', :string, nil],
        create_header_line: ['Create header line', :boolean, true],
        column_separator: ['Column delimiter', :string, 'comma'],
        custom_separator: ['Custom separator', :any, nil],
        force_quotes: ['Force quotes', :boolean, false],
        lines: ['CSV data lines', :nested, nil]
      )
    end

    it 'requires the column names' do
      expect(action_template.input_schema.field(:column_labels).required).to be_truthy
    end

    it 'offers the six delimiters as ids, then Custom separator' do
      field = action_template.input_schema.field(:column_separator)
      expect(field.enumeration.map { |option| [option[:id], option[:label]] })
        .to eq([%w[comma Comma], %w[space Space], %w[tab Tab], %w[colon Colon], %w[semicolon Semicolon],
                %w[pipe Pipe], ['custom', 'Custom separator'],])
      expect(field.hint).to eq('The character that separates columns in the CSV contents.')
    end

    it 'offers exactly the delimiters the step can write' do
      expect(action_template.input_schema.field(:column_separator).enumeration.pluck(:id))
        .to eq(IPaaS::Job::Csv::SEPARATORS.keys + ['custom'])
    end

    it 'takes a list of lines that must be mapped, keeping keys for the step to check' do
      field = action_template.input_schema.field(:lines)
      expect([field.array, field.remove_unmapped_fields, field.mapping_required, field.required])
        .to eq([true, false, true, false])
    end

    it 'is the connector whose any-typed constants the designer keeps as text' do
      expect(action_template.connector.uuid).to eq(IPaaS::Job::Csv::CONNECTOR_UUID)
    end
  end

  describe 'output_schema' do
    it 'has one text output, CSV contents' do
      fields = action_template.output_schema.first.fields.map { |field| [field.id, field.label, field.type] }
      expect(fields).to eq([[:csv_lines, 'CSV contents', :string]])
    end
  end

  describe 'after_update' do
    def lines_field(input)
      action(input).input_schema.field(:lines)
    end

    it 'builds one any-typed field per name, labelled with the trimmed name' do
      fields = lines_field({ column_labels: " ID\n\nSubject \n  \nID" }).fields
      expect(fields.map { |field| [field.id.to_s, field.label, field.type] })
        .to eq([['column_0', 'ID', :any], ['column_1', 'Subject', :any], ['column_2', 'ID', :any]])
    end

    it 'builds no field without column names' do
      expect(lines_field([]).fields).to eq([])
    end

    it 'leaves the column names required unless they hold only blank lines' do
      required = ['a', "\n \n", '', nil].map do |labels|
        fresh_action({ column_labels: labels, lines: [] }).input_schema.field(:column_labels).required
      end
      expect(required).to eq([true, false, true, true])
    end

    it 'cuts a label to 120 characters, so a longer name keeps the step valid' do
      step = action({ column_labels: 'x' * 121, lines: [] })
      labels = step.input_schema.field(:lines).fields.map(&:label)
      expect([step.valid?, labels.map(&:size)]).to eq([true, [120]])
    end

    it 'hides the custom separator while a listed delimiter is picked' do
      expect(action({ column_labels: 'a', column_separator: 'semicolon' }).input_schema.field(:custom_separator))
        .to have_attributes(visibility: 'hidden')
    end

    it 'shows the custom separator once Custom separator is picked' do
      expect(action({ column_labels: 'a', column_separator: 'custom' }).input_schema.field(:custom_separator))
        .to have_attributes(visibility: 'visible')
    end

    it 'keeps one field per name when a mapped line makes it run twice' do
      fields = lines_field([{ field_id: 'column_labels', fixed: "a\nb" },
                            { field_id: 'lines', nested: [{ field_id: 'column_0', fixed: 'x' }] },]).fields
      expect(fields.map { |field| field.id.to_s }).to eq(%w[column_0 column_1])
    end
  end

  describe 'run' do
    let(:rows) do
      [
        { 'column_0' => 1001, 'column_1' => 'Printer, 3rd floor', 'column_2' => 'John "Johnny" Smith',
          'column_3' => 'Yes', },
        { 'column_0' => 1002, 'column_1' => "Laptop won't boot", 'column_2' => 'Anna Müller', 'column_3' => 'No' },
        { 'column_0' => 1003, 'column_1' => "VPN drops\nevery hour", 'column_2' => 'Raj Patel', 'column_3' => 'Yes' },
      ]
    end
    let(:labels) { "ID\nSubject\nRequester\nOpen?" }

    def proc_lines(labels, source)
      [{ field_id: 'column_labels', fixed: labels }, { field_id: 'lines', proc: source }]
    end

    it 'writes the header and one quoted-where-needed line per entry' do
      output = run_action({ column_labels: labels, lines: rows })
      expect(output[:csv_lines]).to eq(<<~CSV)
        ID,Subject,Requester,Open?
        1001,"Printer, 3rd floor","John ""Johnny"" Smith",Yes
        1002,Laptop won't boot,Anna Müller,No
        1003,"VPN drops
        every hour",Raj Patel,Yes
      CSV
    end

    it 'writes a semicolon with force quotes' do
      output = run_action({ column_labels: labels, lines: rows.first(1), column_separator: 'semicolon',
                            force_quotes: true, })
      expect(output[:csv_lines]).to eq(%("ID";"Subject";"Requester";"Open?"\n) +
                                       %("1001";"Printer, 3rd floor";"John ""Johnny"" Smith";"Yes"\n))
    end

    it 'leaves the header out when asked' do
      output = run_action({ column_labels: labels, lines: rows.first(1), create_header_line: false })
      expect(output[:csv_lines]).to eq(%(1001,"Printer, 3rd floor","John ""Johnny"" Smith",Yes\n))
    end

    it 'writes the custom separator as typed when Custom separator is picked' do
      output = run_action({ column_labels: "a\nb", lines: [{ 'column_0' => 'x', 'column_1' => 'y;z' }],
                            column_separator: 'custom', custom_separator: '; ', })
      expect(output[:csv_lines]).to eq(%(a; b\nx; "y;z"\n))
    end

    it 'falls back to a comma when Custom separator is picked and nothing is typed' do
      output = run_action({ column_labels: "a\nb", lines: [{ 'column_0' => 'x', 'column_1' => 'y' }],
                            column_separator: 'custom', })
      expect(output[:csv_lines]).to eq("a,b\nx,y\n")
    end

    it 'ignores a typed custom separator while a listed delimiter is picked' do
      output = run_action({ column_labels: "a\nb", lines: [{ 'column_0' => 'x', 'column_1' => 'y' }],
                            column_separator: 'semicolon', custom_separator: '||', })
      expect(output[:csv_lines]).to eq("a;b\nx;y\n")
    end

    it 'falls back to a comma for an empty separator' do
      output = run_action({ column_labels: "a\nb", lines: [{ 'column_0' => 'x', 'column_1' => 'y' }],
                            column_separator: '', })
      expect(output[:csv_lines]).to eq("a,b\nx,y\n")
    end

    it 'refuses the step while nothing is mapped under the lines' do
      expect { run_action({ column_labels: labels }) }
        .to raise_error(IPaaS::Error, "Action invalid: Input mapping invalid: Field 'lines' is required.")
    end

    it 'writes the header only for mapped lines that give no line' do
      expect(run_action({ column_labels: labels, lines: [] })[:csv_lines]).to eq("ID,Subject,Requester,Open?\n")
    end

    it 'fails the job for more lines than the limit' do
      stub_const('IPaaS::Job::Csv::MAX_LINES', 2)
      expect { run_action({ column_labels: 'a', lines: Array.new(3) { { 'column_0' => 'x' } } }) }
        .to raise_error(IPaaS::Job::FailJob, IPaaS::Job::Csv::TOO_MANY_LINES)
    end

    it 'logs the counts, not the values' do
      log = StringIO.new
      action({ column_labels: labels, lines: rows }).logger = Logger.new(log)
      run_action

      expect(log.string).to include('Composed a CSV of 3 rows and 4 columns, ')
      expect(log.string).not_to include('Printer')
    end

    it 'fails the job for a column holding a list, naming the line and the column' do
      expect { run_action({ column_labels: 'a', lines: [{ 'column_0' => [1, 2] }] }) }
        .to raise_error(IPaaS::Job::FailJob, "Invalid CSV data lines: line 1 contains a list value in 'column_0'")
    end

    it 'fails the job naming the cause and the line as the step input shows it, without the nil lines' do
      {
        %([{ 'name' => 'x' }]) => "line 1 contains an invalid key 'name'",
        %([{ column_0: ['a', 'b'] }]) => "line 1 contains a list value in 'column_0'",
        %(['']) => 'line 1 is empty text',
        %([{ 'column_00' => 'x' }]) => "line 1 contains an invalid key 'column_00'",
        %([{ 'column_0' => 'a' }, nil, { 'column_0' => 'b', 'name' => 'x' }]) =>
          "line 2 contains an invalid key 'name'",
      }.each do |source, problem|
        fresh_action(proc_lines('a', source))
        expect { run_action }
          .to raise_error(IPaaS::Job::FailJob, "Invalid CSV data lines: #{problem}")
      end
    end

    it 'fails the job with the documented message for column names that are only blank lines' do
      ["\n \n", ' ', "\r\n\t"].each do |labels|
        fresh_action({ column_labels: labels, lines: [{ 'column_0' => 'x' }] })
        expect { run_action }
          .to raise_error(IPaaS::Job::FailJob, IPaaS::Job::Csv::NO_COLUMNS)
      end
    end

    it 'still refuses the step for empty column names' do
      expect { run_action([{ field_id: 'column_labels', fixed: '' }, { field_id: 'lines', proc: '[]' }]) }
        .to raise_error(IPaaS::Error, "Action invalid: Input mapping invalid: Field 'column_labels' is required.")
    end

    it 'writes a UTC time with +00:00, as Workato does' do
      lines = "[{ 'column_0' => '2026-12-09T10:00:00+05:30'.to_datetime }]"
      expect(run_action(proc_lines('at', lines))[:csv_lines]).to eq("at\n2026-12-09T04:30:00.000000+00:00\n")
    end

    it 'writes the header only when a formula gives no list' do
      expect(run_action(proc_lines("a\nb", 'nil'))[:csv_lines]).to eq("a,b\n")
    end

    it 'writes the header only when a formula gives false for no rows' do
      source = "rows = []; rows.present? && rows.map { |row| { 'column_0' => row } }"
      expect(run_action(proc_lines("a\nb", source))[:csv_lines]).to eq("a,b\n")
    end

    it 'keeps the header when a formula gives nil for it' do
      output = run_action([{ field_id: 'column_labels', fixed: "a\nb" },
                           { field_id: 'create_header_line', proc: 'nil' },
                           { field_id: 'lines', proc: '[]' },])
      expect(output[:csv_lines]).to eq("a,b\n")
    end

    it 'writes a name longer than 120 characters in full' do
      output = run_action({ column_labels: 'x' * 121, lines: [{ 'column_0' => 'y' }] })
      expect(output[:csv_lines]).to eq("#{'x' * 121}\ny\n")
    end

    it 'writes an empty line for a line that maps only a column past the last name' do
      output = run_action([{ field_id: 'column_labels', fixed: "a\nb" },
                           { field_id: 'lines', nested: [{ field_id: 'column_2', fixed: 'x' }] },])
      expect(output[:csv_lines]).to eq("a,b\n,\n")
    end

    it 'refuses a text line from a formula' do
      expect { run_action(proc_lines('a', "['abc']")) }
        .to raise_error(IPaaS::Error, /Type of field 'lines\[0\]' invalid, expected Hash found String\./)
    end

    it 'ignores an empty line entry next to a filled one' do
      output = run_action([{ field_id: 'column_labels', fixed: "a\nb" },
                           { field_id: 'lines', nested: [{ field_id: 'column_0', fixed: 'x' }] },
                           { field_id: 'lines' },])
      expect(output[:csv_lines]).to eq("a,b\nx,\n")
    end

    it 'skips the nil and false lines a formula gives for the items it filters out' do
      filtered = "[1, 2, 3].map { |i| { 'column_0' => i } if i != 2 }"
      expect(run_action(proc_lines("a\nb", filtered))[:csv_lines]).to eq("a,b\n1,\n3,\n")
    end

    it 'skips a false line a formula gives' do
      expect(run_action(proc_lines("a\nb", "[{ 'column_0' => 'x' }, false]"))[:csv_lines]).to eq("a,b\nx,\n")
    end

    it 'fails the job for lines a formula keyed by the column names, naming the key' do
      expect { run_action(proc_lines("ID\nSubject", "[{ 'ID' => 1001, 'Subject' => 'Printer' }]")) }
        .to raise_error(IPaaS::Job::FailJob, "Invalid CSV data lines: line 1 contains an invalid key 'ID'")
    end
  end
end
