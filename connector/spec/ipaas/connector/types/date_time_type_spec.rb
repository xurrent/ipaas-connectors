require 'spec_helper'

describe IPaaS::Connector::Types::DateTimeType do
  it 'should define the ruby class' do
    expect(subject.ruby_class).to eq(DateTime)
  end

  it 'should return true for nested?' do
    expect(subject.nested?).to be_truthy
  end

  it 'should return true for variable_resolvable?' do
    expect(subject.variable_resolvable?).to be_truthy
  end

  describe 'resolve' do
    def validate_type(resolved)
      expect(resolved).to be_a(subject.ruby_class), "Expected #{subject.ruby_class} got #{resolved.class}"
    end

    it 'should leave nils untouched' do
      expect(subject.resolve(nil)).to be_nil
    end

    it 'should resolve date time with timezone' do
      resolved = subject.resolve('Tue, 11 Jun 2024 16:55:50 +0200')
      validate_type(resolved)
      {
        year: 2024,
        month: 6,
        day: 11,
        hour: 16,
        utc_offset: 7200,
        minute: 55,
      }.each do |attribute, expected|
        expect(resolved.send(attribute)).to eq(expected)
      end
    end

    it 'should convert date to date time at start of day' do
      resolved = subject.resolve(Date.parse('Tue, 11 Jun 2024'))
      validate_type(resolved)
      {
        year: 2024,
        month: 6,
        day: 11,
        hour: 0,
        utc_offset: 0,
        minute: 0,
      }.each do |attribute, expected|
        expect(resolved.send(attribute)).to eq(expected)
      end
    end

    it 'should resolve from resolved field mapping' do
      resolved = subject.resolve(
        {
          date: Date.parse('Tue, 11 Jun 2024'),
          time: Time.parse('2021-01-01 09:49:29.21267 +0200'),
          time_zone: 'America/New_York',
        }
      )
      validate_type(resolved)
      {
        year: 2024,
        month: 6,
        day: 11,
        hour: 9,
        min: 49,
        sec: 29,
        utc_offset: -14_400,
      }.each do |attribute, expected|
        expect(resolved.send(attribute)).to eq(expected)
      end
    end

    def resolve_nested(time, date: Date.new(2026, 12, 9))
      subject.resolve({ date: date, time: time, time_zone: 'Rome' }.with_indifferent_access)
    end

    it 'should resolve a time of day in the time zone' do
      expect(resolve_nested('10:00')).to eq(DateTime.new(2026, 12, 9, 10, 0, 0, '+01:00'))
      expect(resolve_nested('10:00:30')).to eq(DateTime.new(2026, 12, 9, 10, 0, 30, '+01:00'))
      expect(resolve_nested('9:05', date: Date.new(2026, 7, 1))).to eq(DateTime.new(2026, 7, 1, 9, 5, 0, '+02:00'))
    end

    it 'should take the hour, minute and second of a timestamp as the time of day' do
      expect(resolve_nested('2021-01-01T09:49:29+02:00')).to eq(DateTime.new(2026, 12, 9, 9, 49, 29, '+01:00'))
      expect(resolve_nested(Time.new(2021, 1, 1, 16, 5, 0, '-05:00')))
        .to eq(DateTime.new(2026, 12, 9, 16, 5, 0, '+01:00'))
    end

    it 'should take the time of a timestamp whose offset follows a space or a plain time' do
      ['2021-01-01 09:49:29 +02:00', '2021-01-01 09:49:29.0000000 +02:00', '1/1/2021 9:49:29 AM -05:00'].each do |time|
        expect(resolve_nested(time)).to eq(DateTime.new(2026, 12, 9, 9, 49, 29, '+01:00'))
      end
      expect(resolve_nested('09:49+02:00')).to eq(DateTime.new(2026, 12, 9, 9, 49, 0, '+01:00'))
    end

    it 'should read 24:00 as the end of the day' do
      expect(resolve_nested('24:00')).to eq(DateTime.new(2026, 12, 10, 0, 0, 0, '+01:00'))
    end

    it 'should read a time of day written with AM or PM or with spaces around it' do
      expect(resolve_nested('10:00 AM')).to eq(DateTime.new(2026, 12, 9, 10, 0, 0, '+01:00'))
      expect(resolve_nested('2:30 PM')).to eq(DateTime.new(2026, 12, 9, 14, 30, 0, '+01:00'))
      expect(resolve_nested(' 10:00 ')).to eq(DateTime.new(2026, 12, 9, 10, 0, 0, '+01:00'))
    end

    it 'should not read a number, a date or a time past the end of the day as a time of day' do
      [36_000, 43_200, 34_200, 10.3, '43200', '1030', '10', '2026-12-01', '24:30', '24:00:00.5', '10:60', nil]
        .each do |time|
        expect(resolve_nested(time)[:time]).to eq(time)
      end
    end

    it 'should not read a time of day from a row or a list' do
      [{ 'Start At' => '01.12.2026 16:00' }, ['01.12.2026 16:00']].each do |time|
        expect(resolve_nested(time)[:time]).to eq(time)
      end
    end

    it 'should not build from a date that does not exist or is not a date' do
      ['31.02.2026', '16:00', 'garbage', 20_261_209, nil].each do |date|
        expect(resolve_nested('10:00', date: date)[:date]).to eq(date)
      end
    end

    it 'should not build without a time zone' do
      [nil, ''].each do |time_zone|
        resolved = subject.resolve({ date: Date.new(2026, 12, 9), time: '10:00', time_zone: time_zone })
        expect(resolved[:time_zone]).to eq(time_zone)
      end
    end

    it 'should take the day a Time value falls on in the time zone as the date' do
      expect(resolve_nested('10:00', date: Time.utc(2026, 12, 9, 23, 30)))
        .to eq(DateTime.new(2026, 12, 10, 10, 0, 0, '+01:00'))
    end

    it 'should take the date a DateTime value is written with, as the date field does' do
      expect(resolve_nested('10:00', date: DateTime.new(2026, 12, 9, 23, 30, 0, '+00:00')))
        .to eq(DateTime.new(2026, 12, 9, 10, 0, 0, '+01:00'))
    end

    it 'should read the parts of a hash keyed by text' do
      expect(subject.resolve({ 'date' => '2026-12-09', 'time' => '10:00', 'time_zone' => 'Rome' }))
        .to eq(DateTime.new(2026, 12, 9, 10, 0, 0, '+01:00'))
    end

    it 'should read the date and the time zone of a hash as their own fields read them' do
      expect(subject.resolve({ date: '01.07.2026', time: '09:30', time_zone: 'rome' }))
        .to eq(DateTime.new(2026, 7, 1, 9, 30, 0, '+02:00'))
      expect(subject.resolve({ date: '2026-07-01T23:30:00Z', time: '10:00', time_zone: 'Rome' }))
        .to eq(DateTime.new(2026, 7, 1, 10, 0, 0, '+02:00'))
    end

    it 'should return the hash when an error occurs' do
      resolved = subject.resolve(
        {
          date: Date.parse('Tue, 11 Jun 2024'),
          time: 'foo',
          time_zone: 'America/New_York',
        }
      )
      expect(resolved[:date]).to eq(Date.parse('Tue, 11 Jun 2024'))
      expect(resolved[:time]).to eq('foo')
      expect(resolved[:time_zone]).to eq('America/New_York')
    end

    it 'should not convert time to date time' do
      time = Time.now
      expect(subject.resolve(time)).to eq(time)
    end

    it 'should not convert integers' do
      expect(subject.resolve(42)).to eq(42)
    end

    it 'should not error on invalid strings' do
      expect(subject.resolve('foo')).to eq('foo')
    end
  end

  it 'should provide an example' do
    field = IPaaS::Connector::Schema::Field.new(id: :foo, label: 'Foo', type: :date_time)
    date_time = IPaaS.use_time_zone('central_time') { DateTime.now.in_time_zone.change(hour: 12, min: 0) }
    expect(subject.example(field)).to eq(date_time)
  end

  describe 'schema' do
    let(:schema) { subject.schema }

    [:date, :time, :time_zone]
      .each do |field_id|
      it "should mark #{field_id} as required" do
        expect(schema.field(field_id).required).to be_truthy
      end
    end

    it 'should take the time as a time of day' do
      expect(schema.fields.map { |field| [field.id, field.type] })
        .to eq([[:date, :date], [:time, :time_of_day], [:time_zone, :time_zone]])
    end
  end
end
