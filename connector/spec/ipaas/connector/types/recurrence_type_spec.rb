require 'spec_helper'

describe IPaaS::Connector::Types::RecurrenceType do
  it 'should define the ruby class' do
    expect(subject.ruby_class).to eq(Hash)
  end

  it 'should return true for nested?' do
    expect(subject.nested?).to be_truthy
  end

  it 'should provide an example' do
    field = IPaaS::Connector::Schema::Field.new(id: :foo, label: 'Foo', type: :recurrence)
    example = subject.example(field)
    expect(example[:day]).to eq(%w[monday thursday])
    expect(example[:day_of_month]).to eq([1, 16, -1])
    expect(example[:disabled]).to eq(false)
    expect(example[:frequency]).to eq('monthly')
  end

  describe 'date range validation' do
    let(:date_schema) do
      IPaaS::Connector::Schema.new('reference') do
        field :rec, 'Rec', :recurrence
      end
    end

    def recurrence_nested(start_date, end_date)
      [
        { field_id: :frequency, fixed: 'daily' },
        { field_id: :time_zone, fixed: 'UTC' },
        { field_id: :interval, fixed: 1 },
        { field_id: :time_of_day, fixed: '09:00' },
        { field_id: :start_date, fixed: start_date },
        { field_id: :end_date, fixed: end_date },
      ]
    end

    def resolve_recurrence(start_date:, end_date:)
      mapping = [{ field_id: :rec, nested: recurrence_nested(start_date, end_date) }]
      IPaaS::Connector::Mapping::ResolvedMapping.new(Object.new, date_schema.fields, mapping).resolve
    end

    def nested_errors(resolved, field_id)
      rec = resolved.mapping.detect { |m| m.field_id == :rec }
      rec.nested.detect { |n| n.field_id == field_id }.errors[:base]
    end

    it 'flags both start_date and end_date when the end date is before the start date' do
      resolved = resolve_recurrence(start_date: '2026-06-20', end_date: '2026-06-10')

      expect(resolved).not_to be_valid
      expect(nested_errors(resolved, :start_date)).to include("Field 'start_date' should be on or before 2026-06-10.")
      expect(nested_errors(resolved, :end_date)).to include("Field 'end_date' should be on or after 2026-06-20.")
    end

    it 'accepts a recurrence whose end date is on or after the start date' do
      expect(resolve_recurrence(start_date: '2026-06-10', end_date: '2026-06-20')).to be_valid
    end
  end

  describe 'time of day' do
    let(:time_schema) do
      IPaaS::Connector::Schema.new('reference') do
        field :rec, 'Rec', :recurrence
      end
    end

    def resolve_time_of_day(time_of_day)
      nested = [
        { field_id: :frequency, fixed: 'daily' },
        { field_id: :time_zone, fixed: 'UTC' },
        { field_id: :interval, fixed: 1 },
        { field_id: :time_of_day, **time_of_day },
      ]
      mapping = [{ field_id: :rec, nested: nested }]
      IPaaS::Connector::Mapping::ResolvedMapping.new(Object.new, time_schema.fields, mapping).resolve
    end

    it 'refuses a row or a list a Proc hands to the time of day' do
      { "{ 'Start At' => '01.12.2026 16:00' }" => Hash, "['01.12.2026 16:00']" => Array }.each do |row, kind|
        resolved = resolve_time_of_day(proc: row)
        expect(resolved).not_to be_valid
        expect(resolved.errors[:base])
          .to eq(["Nested field 'rec' invalid: Type of field 'time_of_day' invalid, expected String found #{kind}."])
      end
    end

    it 'refuses a time it could only guess from an offset or a range' do
      ["'9.30 pm +01:00'", "'+01:00'", "'9-5pm'", "'9h–18'"].each do |text|
        resolved = resolve_time_of_day(proc: text)
        expect(resolved).not_to be_valid
        expect(resolved.errors[:base]).to eq(["Nested field 'rec' invalid: Field 'time_of_day' is invalid."])
      end
    end

    it 'refuses a time past 24:00 and accepts 24:00 itself' do
      resolved = resolve_time_of_day(fixed: '24:30')
      expect(resolved).not_to be_valid
      expect(resolved.errors[:base]).to eq(["Nested field 'rec' invalid: Field 'time_of_day' is invalid."])
      expect(resolve_time_of_day(fixed: '24:00')).to be_valid
    end
  end

  describe 'schema' do
    let(:schema) { subject.schema }

    [:frequency, :time_zone, :interval, :time_of_day, :day, :day_of_month, :day_of_week_index, :day_of_week_day,
     :month_of_year,]
      .each do |field_id|
      it "should mark #{field_id} as required" do
        expect(schema.field(field_id).required).to be_truthy
      end
    end

    {
      frequency: 'monthly',
      disabled: false,
      time_zone: 'UTC',
      interval: 4,
      day: %w[monday thursday],
      day_of_month: [1, 16, -1],
      day_of_week_index: 3,
      day_of_week_day: 'monday',
      month_of_year: [2, 4],
    }.each do |field_id, sample|
      it "should define sample of #{field_id} as #{sample.inspect}" do
        expect(schema.field(field_id).sample).to eq(sample)
      end
    end

    {
      frequency: %w[no_repeat minutely hourly daily weekly monthly yearly],
      day: %w[sunday monday tuesday wednesday thursday friday saturday],
      day_of_month: (1..31).to_a + [-1],
      day_of_week_index: [1, 2, 3, 4, -1],
      day_of_week_day: %w[sunday monday tuesday wednesday thursday friday saturday],
      month_of_year: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12],
    }.each do |field_id, enumeration|
      it "should define enumeration of #{field_id} as #{enumeration.inspect}" do
        expect(schema.field(field_id).enumeration.pluck(:id)).to eq(enumeration)
      end
    end

    it 'should define a min of 1 for interval' do
      expect(schema.field(:interval).min).to eq(1)
    end

    [:day, :day_of_month, :month_of_year]
      .each do |field_id|
      it "should mark #{field_id} as array" do
        expect(schema.field(field_id).array).to be_truthy
      end
    end

    context 'on config update' do
      STANDARD_RECURRENCE_FIELDS = [
        :frequency, :disabled, :time_zone, :interval, :time_of_day, :start_date, :end_date,
      ].freeze

      # Copy-on-resolve (request #80388755): a shared value-type singleton is never mutated in
      # place, so per-frequency field state lives on the resolved value's fields, not the schema.
      it 'should disable and hide all fields when disabled is true' do
        resolved = schema.resolve(Object.new, [{ field_id: 'disabled', fixed: true }])
        should_have_active_fields(resolved, [:disabled])
      end

      it 'should not disable required fields when frequency is daily' do
        resolved = schema.resolve(Object.new, [{ field_id: 'frequency', fixed: 'daily' }])
        expected_fields = [:frequency, :disabled, :time_zone, :interval, :time_of_day, :start_date, :end_date]
        should_have_active_fields(resolved, expected_fields)
      end

      it 'should disable all fields except for disabled and frequency when not repeating' do
        resolved = schema.resolve(Object.new, [{ field_id: 'frequency', fixed: 'no_repeat' }])
        should_have_active_fields(resolved, [:frequency, :disabled])
      end

      it 'should enable "day" for weekly recurrence' do
        resolved = schema.resolve(Object.new, [{ field_id: 'frequency', fixed: 'weekly' }])
        should_have_active_fields(resolved, [:day] + STANDARD_RECURRENCE_FIELDS)
      end

      it 'should enable "day_of_month" for monthly recurrence' do
        resolved = schema.resolve(Object.new, [{ field_id: 'frequency', fixed: 'monthly' }])
        should_have_active_fields(resolved, [:day_of_week, :day_of_month] + STANDARD_RECURRENCE_FIELDS)
      end

      it 'should enable "day_of_week_index" and "day_of_week_day" for monthly recurrence when day_of_week is true' do
        resolved = schema.resolve(Object.new, [
          { field_id: 'frequency', fixed: 'monthly' },
          { field_id: 'day_of_week', fixed: true },
        ])
        should_have_active_fields(resolved,
                                  [:day_of_week, :day_of_week_index, :day_of_week_day] + STANDARD_RECURRENCE_FIELDS)
      end

      it 'should enable "month_of_year" for yearly recurrence' do
        resolved = schema.resolve(Object.new, [{ field_id: 'frequency', fixed: 'yearly' }])
        should_have_active_fields(resolved, [:day_of_week, :month_of_year] + STANDARD_RECURRENCE_FIELDS)
      end

      it 'should enable "day_of_week_index" and "day_of_week_day" for yearly recurrence when day_of_week is true' do
        resolved = schema.resolve(Object.new, [
          { field_id: 'frequency', fixed: 'yearly' },
          { field_id: 'day_of_week', fixed: true },
        ])
        should_have_active_fields(resolved, [:day_of_week, :day_of_week_index, :day_of_week_day,
                                             :month_of_year,] + STANDARD_RECURRENCE_FIELDS)
      end

      it 'should not require time_of_day for hourly recurrence' do
        resolved = schema.resolve(Object.new, [{ field_id: 'frequency', fixed: 'hourly' }])
        expect(resolved_field(resolved, :time_of_day).required).to be_falsey

        %w[daily weekly monthly yearly].each do |frequency|
          resolved = schema.resolve(Object.new, [{ field_id: 'frequency', fixed: frequency }])
          expect(resolved_field(resolved, :time_of_day).required).to be_truthy
        end
      end

      it 'bounds end_date by start_date and start_date by end_date' do
        resolved = schema.resolve(Object.new, [
          { field_id: 'frequency', fixed: 'daily' },
          { field_id: 'start_date', fixed: '2026-06-10' },
          { field_id: 'end_date', fixed: '2026-06-20' },
        ])

        expect(resolved_field(resolved, :end_date).min_date).to eq('2026-06-10')
        expect(resolved_field(resolved, :start_date).max_date).to eq('2026-06-20')
      end

      it 'leaves date bounds unset when the sibling date is absent' do
        resolved = schema.resolve(Object.new, [
          { field_id: 'frequency', fixed: 'daily' },
          { field_id: 'start_date', fixed: '2026-06-10' },
        ])

        expect(resolved_field(resolved, :end_date).min_date).to eq('2026-06-10')
        expect(resolved_field(resolved, :start_date).max_date).to be_nil
      end

      # Pins the !no_repeat guard: without it both bounds are set from the mapped dates.
      it 'does not set date bounds when the frequency is no_repeat' do
        resolved = schema.resolve(Object.new, [
          { field_id: 'frequency', fixed: 'no_repeat' },
          { field_id: 'start_date', fixed: '2026-06-10' },
          { field_id: 'end_date', fixed: '2026-06-20' },
        ])

        expect(resolved_field(resolved, :end_date).min_date).to be_nil
        expect(resolved_field(resolved, :start_date).max_date).to be_nil
      end

      it 'does not mutate the shared singleton when resolving' do
        schema.resolve(Object.new, [{ field_id: 'frequency', fixed: 'weekly' }])
        # day_of_month is irrelevant to a weekly recurrence, so an in-place resolve would
        # flip the singleton's copy to disabled. Assert the pristine build value (false, the
        # DSL default) rather than a self-referential snapshot that also holds when mutated.
        expect(schema.field(:day_of_month).disabled).to be(false)
      end

      def should_have_active_fields(resolved, active_field_ids)
        expect(enabled_fields(resolved).map(&:id)).to contain_exactly(*active_field_ids)
        expect(visible_fields(resolved).map(&:id)).to contain_exactly(*active_field_ids)
      end

      def enabled_fields(resolved)
        resolved.fields.reject(&:disabled)
      end

      def visible_fields(resolved)
        resolved.fields.select { |f| f.visibility == 'visible' }
      end

      def resolved_field(resolved, id)
        resolved.fields.detect { |f| f.id == id }
      end
    end

    context 'when a previous resolve raised an exception (regression: request #77167827)' do
      # RecurrenceType.schema is a process-wide singleton. A raising resolve must not leave it in a
      # state that breaks later resolves. Copy-on-resolve (#80388755) makes this structural: the
      # singleton's @resolving/@context are never set — only the throwaway per-request copy's are.

      it 'still runs after_update on subsequent resolves' do
        expect { schema.resolve(Object.new, 'not a hash') }.to raise_error(IPaaS::Error)

        resolved = schema.resolve(Object.new, [
          { field_id: 'frequency', fixed: 'daily' },
          { field_id: 'time_of_day', fixed: '09:00' },
        ])

        [:day, :day_of_month, :day_of_week_index, :day_of_week_day, :month_of_year].each do |id|
          expect(resolved.fields.detect { |f| f.id == id }.disabled).to be_truthy
        end
        expect(resolved.fields.detect { |f| f.id == :time_zone }.disabled).to be_falsey
        expect(resolved.fields.detect { |f| f.id == :interval }.disabled).to be_falsey
      end
    end
  end
end
