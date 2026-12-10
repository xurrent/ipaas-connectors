class CsvConnector < IPaaS::Connector::Definition
  connector '019f1ece-63b0-789a-b7e7-f91dc56619c5' do
    name 'CSV'
    avatar '/assets/icons/filetype-csv.svg'
    description <<~END_OF_DESCRIPTION
      ## Overview
      Utility connector for working with CSV content inside a runbook. Parse CSV turns an in-memory CSV string, typically the output of a previous action or a small fetch, into a header row and positional data rows for follow-up steps. Compose CSV does the reverse: it turns a list of lines into CSV text.

      ## Actions

      ### Parse CSV
      Parses the supplied CSV `content` string into an optional `header` and positional `rows`, normalising the input to UTF-8 first. Each row is a list of string cells; ragged rows keep their own length, and blank lines are skipped.

      **Use case**: turn a CSV payload (an export, a report body, an attachment already read into a string) into structured rows a runbook can iterate over.

      #### Input Parameters

      | Parameter | Type | Required | Default | Description |
      |---|---|---|---|---|
      | `content` | String | Yes | - | The CSV text to parse |
      | `headers` | Boolean | No | `true` | Treat the first row as a header row |
      | `col_sep` | String | No | `,` | Field delimiter |
      | `quote_char` | String | No | `"` | Quote character |
      | `declared_encoding` | String | No | `UTF-8` | Fallback encoding used only when the input has no byte-order mark (e.g. `UTF-8`, `Windows-1252`) |

      #### Output

      | Field | Type | Description |
      |---|---|---|
      | `header` | String[] | The first row when `headers` is `true`; otherwise empty |
      | `rows` | Array[] | Data rows; each row is a list of string cells (positional; ragged rows preserved) |
      | `truncated` | Boolean | `true` when the file had more rows than the action returned |
      | `source_encoding` | String | The encoding detected (from a byte-order mark) or declared, used before transcoding to UTF-8 |
      | `lossy_encoding` | Boolean | `true` when transcoding replaced bytes or characters that have no UTF-8 representation |

      #### Example Input

      ```json
      {
        "content": "name,city\\nAlice,NYC\\nBob,LA\\n"
      }
      ```

      #### Example Output

      ```json
      {
        "header": ["name", "city"],
        "rows": [["Alice", "NYC"], ["Bob", "LA"]],
        "truncated": false,
        "source_encoding": "UTF-8",
        "lossy_encoding": false
      }
      ```

      #### Error Handling
      Malformed input that even liberal parsing cannot handle fails the job with a clear message, as does an invalid option (unknown `declared_encoding`, an empty `col_sep`, a multi-character `quote_char`). A row wider than 16,384 columns also fails the job; that width signals a `col_sep` that does not match the data. Ragged rows and lossy transcodes pass through: rows keep their own length, and `lossy_encoding` flags the transcode.

      #### Best Practices
      - Zip `header` with each row at the mapping layer for name-based access.
      - The action returns at most 65,536 rows (not configurable); branch on `truncated` to detect a partially-read file.
      - Check `lossy_encoding` before trusting text that may not have been UTF-8.

      ### Compose CSV
      Turns `lines` into CSV text, one line per entry and one column per name in `column_labels`. Values are written as Ruby's CSV writer writes them: a value holding the delimiter, a quote or a line break is quoted, inner quotes are doubled, every line ends in LF, and there is no byte order mark. The text is always UTF-8.

      **Use case**: build a CSV for an email attachment, an HTTP body or a Xurrent import from the rows of an earlier step.

      #### Input Parameters

      | Parameter | Type | Required | Default | Description |
      |---|---|---|---|---|
      | `column_labels` | String | Yes | - | One column name per line. Names are trimmed; blank lines add no column; duplicates are kept |
      | `create_header_line` | Boolean | No | `true` | Write the names as the first line |
      | `column_separator` | String | No | `comma` | `comma`, `space`, `tab`, `colon`, `semicolon`, `pipe` or `custom` |
      | `custom_separator` | Any | No | - | Shown when the delimiter is `custom`: the separator itself, any text. Empty means a comma |
      | `force_quotes` | Boolean | No | `false` | Quote every field, the header and empty fields too |
      | `lines` | Object[] | No | - | One entry per line, with fields `column_0` … `column_N` in the order of the names. A formula returns a list of objects keyed `column_0` … `column_N` |

      #### Output

      | Field | Type | Description |
      |---|---|---|
      | `csv_lines` | String | The whole CSV |

      #### Values
      Numbers and booleans are written as Ruby prints them, times as ISO 8601 with six digits and a numeric offset, in UTC unless a formula put them in a time zone, dates as `2026-11-27`, and an object as `{"k"=>"v"}`. A UTC time ends in `+00:00`, never `Z`: `2026-12-09T04:30:00.000000+00:00`. A time a formula put in a zone keeps that zone's offset, for example `+05:30`. A time taken from an earlier step arrives as the text that step stored, often without its fraction of a second, and is written as it is; in a formula, `&.in_time_zone('UTC')` writes it in UTC with six digits. An object a formula turns into text itself (with `to_s`, or inside a string) is written as Ruby prints it: `{"k" => "v"}`. A nil value or an unmapped column gives an empty field; an empty string gives `""`. Text in another encoding is written as UTF-8.

      #### Error Handling
      A `nil` or `false` line is skipped. A line that is an object with a key other than `column_N`, a blank text or empty list line, or a column holding a list, fails the step with "Invalid CSV data lines: line N …", which names the line and the cause, for example "Invalid CSV data lines: line 3 contains an invalid key 'name'". N counts the lines from 1 as the step input in the job log shows them, after a formula's `nil` and `false` lines are dropped. Any other text or list line fails with "Type of field 'lines[N]' invalid, expected Hash found …", where N counts from 0. A value that is not text in any encoding, or a secret, fails with "Error calculating input for field 'column_N': …". A custom separator the writer cannot use fails with "Could not compose the CSV: …". Column names that a formula or variable gives as only spaces and blank lines fail the step with "Please configure at least one CSV column.". Empty column names, and typed ones made only of spaces and blank lines (which are not saved), fail with "Field 'column_labels' is required.".

      #### Best Practices
      - Mappings are positional: inserting or deleting a name in the middle moves every later mapping.
      - No lines give the header only; with the header off they give an empty string.
      - The job log shows the step's input and the CSV as they are: the log filter that hides fields such as `email` or `note` does not see values once they are in `column_N` or `csv_lines`.
      - A secret is refused. Decrypting it in a formula writes its value in plain text into the job log and into any test case made from the job.
    END_OF_DESCRIPTION

    action '019f1ece-63b0-7d72-bdf3-3f1ee278967e' do
      name 'Parse CSV'
      avatar '/assets/icons/filetype-csv.svg'
      description <<~END_OF_DESCRIPTION
        Parses an in-memory CSV string into a `header` (optional) and positional `rows`, normalising the input to UTF-8 first. Blank lines are skipped.

        **Use case**: turn a CSV payload from an upstream action into structured rows a runbook can iterate over.

        ### Input Parameters

        | Parameter | Type | Required | Default | Description |
        |---|---|---|---|---|
        | `content` | String | Yes | - | The CSV text to parse |
        | `headers` | Boolean | No | `true` | Treat the first row as a header row |
        | `col_sep` | String | No | `,` | Field delimiter |
        | `quote_char` | String | No | `"` | Quote character |
        | `declared_encoding` | String | No | `UTF-8` | Fallback encoding used only when the input has no byte-order mark |

        ### Example Input

        ```json
        {
          "content": "name,city\\nAlice,NYC\\n"
        }
        ```

        ### Output

        | Field | Type | Description |
        |---|---|---|
        | `header` | String[] | The first row when `headers` is `true`; otherwise empty |
        | `rows` | Array[] | Data rows; each row is a list of string cells (positional; ragged rows preserved) |
        | `truncated` | Boolean | `true` when the file had more rows than the action returned |
        | `source_encoding` | String | Encoding detected or declared, used before transcoding to UTF-8 |
        | `lossy_encoding` | Boolean | `true` when transcoding replaced bytes or characters that have no UTF-8 representation |

        ### Example Output

        ```json
        {
          "header": ["name", "city"],
          "rows": [["Alice", "NYC"]],
          "truncated": false,
          "source_encoding": "UTF-8",
          "lossy_encoding": false
        }
        ```

        ### Error Handling
        Unparseable input, an invalid option (unknown `declared_encoding`, empty `col_sep`, multi-character `quote_char`), or a row wider than 16,384 columns (a sign the `col_sep` does not match the data) fails the job with a clear message. Ragged rows keep their own length; `lossy_encoding` flags a lossy transcode.

        ### Best Practices
        - Zip `header` with each row for name-based access.
        - Returns at most 65,536 rows; branch on `truncated` to detect a partially-read file.
        - Check `lossy_encoding` before trusting the text.
      END_OF_DESCRIPTION

      input_schema do
        field :content, 'CSV content', :string, required: true
        field :headers, 'First row is a header', :boolean, default: true
        field :col_sep, 'Column separator', :string, default: ','
        field :quote_char, 'Quote character', :string, default: '"'
        field :declared_encoding, 'Declared encoding', :string,
              default: 'UTF-8',
              visibility: 'optional',
              hint: 'Fallback encoding used only when the input has no byte-order mark (e.g. UTF-8, Windows-1252).'
      end

      output_schema do
        field :header, 'Header', :string, array: true
        field :rows, 'Rows', :any_item_type, array: true
        field :truncated, 'Truncated', :boolean
        field :source_encoding, 'Source encoding', :string
        field :lossy_encoding, 'Lossy encoding', :boolean
      end

      run do
        [{
          output: parse_csv(
            input[:content],
            headers: input[:headers],
            col_sep: input[:col_sep],
            quote_char: input[:quote_char],
            declared_encoding: input[:declared_encoding]
          ),
        }]
      end
    end

    action '01a2302a-6d21-727b-8506-dbdba7fd2e81' do
      name 'Compose CSV'
      avatar '/assets/icons/filetype-csv.svg'
      description <<~END_OF_DESCRIPTION
        Turns a list of up to 100,000 lines into CSV text, one line per entry and one column per name in `column_labels`: LF after every line, no byte order mark, UTF-8. Times are written as ISO 8601 with six digits and a numeric offset, in UTC (`+00:00`, never `Z`) unless a formula put them in a time zone; a time taken from an earlier step is written as that step stored it.

        **Use case**: build a CSV for an email attachment, an HTTP body or a Xurrent import.

        ### Input Parameters

        | Parameter | Type | Required | Default | Description |
        |---|---|---|---|---|
        | `column_labels` | String | Yes | - | One column name per line; trimmed, blank lines dropped, duplicates kept |
        | `create_header_line` | Boolean | No | `true` | Write the names as the first line |
        | `column_separator` | String | No | `comma` | `comma`, `space`, `tab`, `colon`, `semicolon`, `pipe` or `custom` |
        | `custom_separator` | Any | No | - | Shown when the delimiter is `custom`: the separator itself, any text; empty means a comma |
        | `force_quotes` | Boolean | No | `false` | Quote every field |
        | `lines` | Object[] | Yes | - | One entry per line with fields `column_0` … `column_N`; a formula returns objects keyed `column_0` … `column_N`. It must be mapped, but a mapping that gives no lines still composes, with no data lines |

        ### Output

        | Field | Type | Description |
        |---|---|---|
        | `csv_lines` | String | The whole CSV |

        ### Error Handling
        A `nil` or `false` line is skipped. A line that is an object with a key other than `column_N`, a blank text or empty list line, or a column holding a list, fails with "Invalid CSV data lines: line N …", which names the line (counted from 1, as the step input shows it) and the cause, for example "Invalid CSV data lines: line 3 contains an invalid key 'name'"; any other text or list line fails with "Type of field 'lines[N]' invalid, expected Hash found …", where N counts from 0. Column names that a formula or variable gives as only spaces and blank lines fail with "Please configure at least one CSV column."; empty column names, and typed ones made only of spaces and blank lines, fail with "Field 'column_labels' is required.". A value that is not text in any encoding, or a secret, fails with "Error calculating input for field 'column_N': …". A custom separator the writer cannot use fails with "Could not compose the CSV: …". More than 100,000 lines fail with "The CSV contains more rows than the maximum supported limit (100,000)." before any line is written. While nothing is mapped under `lines`, promote and Draft runs fail with "Field 'lines' is required.".

        The job log shows the composed values as they are: the log filter that hides fields such as `email` or `note` does not see them once they are in `column_N` or `csv_lines`.
      END_OF_DESCRIPTION

      input_schema do
        field :column_labels, 'CSV column names', :string,
              required: true,
              hint: 'One column name per line. Each name adds a field under CSV data lines.'
        field :create_header_line, 'Create header line', :boolean, default: true
        field :column_separator, 'Column delimiter', :string,
              default: 'comma',
              hint: 'The character that separates columns in the CSV contents.',
              enumeration: [
                { id: 'comma', label: 'Comma' },
                { id: 'space', label: 'Space' },
                { id: 'tab', label: 'Tab' },
                { id: 'colon', label: 'Colon' },
                { id: 'semicolon', label: 'Semicolon' },
                { id: 'pipe', label: 'Pipe' },
                { id: 'custom', label: 'Custom separator' },
              ]
        field :custom_separator, 'Custom separator', :any,
              visibility: 'hidden',
              hint: 'Any text, for example || or a semicolon followed by a space.'
        field :force_quotes, 'Force quotes', :boolean, default: false
        field :lines, 'CSV data lines', :nested,
              array: true, remove_unmapped_fields: false, mapping_required: true

        after_update do |fields, values|
          names = csv_column_names(values[:column_labels])
          fields.detect { |field| field.id == :column_labels }
                .required = names.any? || values[:column_labels].to_s.empty?
          fields.detect { |field| field.id == :custom_separator }
                .visibility = values[:column_separator] == 'custom' ? 'visible' : 'hidden'
          lines = fields.detect { |field| field.id == :lines }
          lines.fields = []
          names.each_with_index do |name, index|
            lines.field(:"column_#{index}", name[0, 120], :any)
          end
          fields
        end
      end

      output_schema do
        field :csv_lines, 'CSV contents', :string
      end

      run do
        separator = input[:column_separator] == 'custom' ? input[:custom_separator] : input[:column_separator]
        [{
          output: {
            csv_lines: compose_csv(
              input[:column_labels],
              input[:lines],
              create_header_line: input[:create_header_line],
              column_separator: separator,
              force_quotes: input[:force_quotes]
            ),
          },
        }]
      end
    end
  end
end
