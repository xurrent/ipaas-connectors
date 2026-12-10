require 'spec_helper'

describe IPaaS::Connector::Types::TimeOfDayType do
  it 'should define the ruby class' do
    expect(subject.ruby_class).to eq(String)
  end

  it 'should return false for nested?' do
    expect(subject.nested?).to be_falsey
  end

  it 'should provide an example' do
    field = IPaaS::Connector::Schema::Field.new(id: :foo, label: 'Foo', type: :time_of_day)
    expect(subject.example(field)).to eq('14:23:50')
  end

  describe 'resolve' do
    it 'should resolve Time to string' do
      expect(subject.resolve(Time.parse('04:04:21'))).to eq('04:04:21')
    end

    it 'should leave given string in tact' do
      expect(subject.resolve('4:24')).to eq('4:24')
    end

    it 'should resolve a date time and a time with zone to the time of day they show' do
      expect(subject.resolve(DateTime.new(2026, 12, 9, 16, 5, 7, '+01:00'))).to eq('16:05:07')
      expect(subject.resolve(Time.utc(2026, 12, 9, 16, 5, 7).in_time_zone('Rome'))).to eq('17:05:07')
      expect(subject.resolve(Time.utc(2026, 12, 9, 16, 5, 7, 500_000))).to eq('16:05:07.500000000')
    end

    it 'should keep the leading zeros of a fraction of a second' do
      expect(subject.resolve(Time.utc(2026, 12, 9, 16, 5, 7, 5_000))).to eq('16:05:07.005000000')
    end

    it 'should leave a number as its text for validation to refuse' do
      expect(subject.resolve(36_000)).to eq('36000')
      expect(subject.valid?(subject.resolve(36_000))).to be_falsey
    end

    it 'should write a time of day given in other words as hours, minutes and seconds' do
      texts = ['10:00 AM', '2:30 PM', '2026-12-09T10:00:05Z', ' 10:00 ', '10h30', '3pm', '9 PM', '9 p.m.']
      expect(texts.map { |text| subject.resolve(text) })
        .to eq(%w[10:00:00 14:30:00 10:00:05 10:00:00 10:30:00 15:00:00 21:00:00 21:00:00])
    end

    it 'should read a.m. or p.m. written without its last dot' do
      texts = ['9:30 p.m', '12:30 a.m', '4 P.M']
      expect(texts.map { |text| subject.resolve(text) }).to eq(%w[21:30:00 00:30:00 16:00:00])
    end

    it 'should read a.m. or p.m. after a no-break space' do
      expect(["3\u202Fpm", "2:30\u00A0PM"].map { |text| subject.resolve(text) }).to eq(%w[15:00:00 14:30:00])
    end

    it 'should read a timestamp whose seconds or offset follow its time as one time' do
      texts = ['10:00:00 PM', '2026-12-09T10:00:05-05:00', '16:00:00+01:00', '16:00 GMT+01:00',
               '2026-12-09T10:00:00.123+01:00', '2026-12-09T10:00-05:00', '2026-12-01 10:00:00-05', '10:00:00-05',]
      expect(texts.map { |text| subject.resolve(text) })
        .to eq(%w[22:00:00 10:00:05 16:00:00 16:00:00 10:00:00 10:00:00 10:00:00 10:00:00])
    end

    it 'should read a timestamp whose offset follows a space, a time zone name or a plain time' do
      texts = ['2026-12-09 10:00:00 +01:00', '10:00:00 +01:00', '10:00+01:00', '10:00 +01:00',
               '2026-12-09 10:00:00.0000000 +01:00', '12/9/2026 10:00:00 AM -05:00',
               '2026-12-09 10:00:00.000000000 CET +01:00', 'Tue, 09 Dec 2026 10:00 -0500',]
      expect(texts.map { |text| subject.resolve(text) }).to eq(['10:00:00'] * texts.size)
    end

    it 'should leave text that names no hour as it is' do
      ['43200', '10.3', '1030', '10', '2026-12-01', 'noon', 'x' * 200, '1733738400', '1T2345'].each do |text|
        expect(subject.resolve(text)).to eq(text)
      end
    end

    it 'should leave a text with an invalid byte as it is' do
      text = "10:00 \xFF".dup.force_encoding('UTF-8')
      expect(subject.resolve(text)).to equal(text)
    end

    it 'should leave a text longer than Date._parse reads as it is, without timing out' do
      text = "10:00:00 job started\n" * 10_000
      timeout = Regexp.timeout
      Regexp.timeout = 0.5
      expect(subject.resolve(text)).to equal(text)
    ensure
      Regexp.timeout = timeout
    end

    it 'should leave a dotted or run-together 12-hour time as it is for validation to refuse' do
      ['9.30 pm', '9.15 am', '0830 AM'].each do |text|
        expect(subject.resolve(text)).to eq(text)
        expect(subject.valid?(subject.resolve(text))).to be_falsey
      end
    end

    it 'should leave an offset without a time of its own as it is for validation to refuse' do
      ['+01:00', 'UTC+01:00', 'GMT+05:30', '2026-12-09+01:00', '9.30 pm +01:00', '0830 AM +01:00', '10.00 AM +01:00',
       '09-DEC-26 10.00.00.000000 AM +01:00', '-05:00', '2026-12-09-05:00',].each do |text|
        expect(subject.resolve(text)).to eq(text)
        expect(subject.valid?(subject.resolve(text))).to be_falsey
      end
    end

    it 'should leave a time whose offset is past 14 hours as it is for validation to refuse' do
      ['10:00:00 +15:00', '2026-12-09T10:00:00+15:00'].each do |text|
        expect(subject.resolve(text)).to eq(text)
        expect(subject.valid?(subject.resolve(text))).to be_falsey
      end
    end

    it 'should read a time followed by Uhr, hr or hrs' do
      expect(['09:30 Uhr', '16:00 Uhr', '09:30 hrs', '9:30 hr'].map { |text| subject.resolve(text) })
        .to eq(%w[09:30:00 16:00:00 09:30:00 09:30:00])
    end

    it 'should read a timestamp written with month, day or time zone names' do
      texts = ['Tue, 09 Dec 2026 10:00:00 +0100', 'December 9, 2026 4:00 PM', '2026-12-09 10:00:00 UTC',
               '09.12.2026 11:00 CET',]
      expect(texts.map { |text| subject.resolve(text) }).to eq(%w[10:00:00 16:00:00 10:00:00 11:00:00])
    end

    it 'should read an ISO 8601 basic timestamp and an hour written with h alone' do
      expect(%w[20261209T100005Z 9h].map { |text| subject.resolve(text) }).to eq(%w[10:00:05 09:00:00])
    end

    it 'should leave a time beside a word it does not read as it is for validation to refuse' do
      ['2:30 p. m.', '12:30 a. m.', '2:30 P', '2:30 nachm.', '오후 2:30:00', '下午2:30:00', '午後2:30', '1h ago',
       'PM 4:00',].each do |text|
        expect(subject.resolve(text)).to eq(text)
        expect(subject.valid?(subject.resolve(text))).to be_falsey
      end
    end

    it 'should leave a list or a hash written as text as it is for validation to refuse' do
      ['{"Start At": "01.12.2026 16:00"}', '{"Start At" => "01.12.2026 16:00"}', '["01.12.2026 16:00"]',
       '{"t" => "16:00"}',].each do |text|
        expect(subject.resolve(text)).to eq(text)
        expect(subject.valid?(subject.resolve(text))).to be_falsey
      end
    end

    it 'should leave a text with two times as it is for validation to refuse' do
      ['16:00 - 17:00', '01.12.2026 16:00,02.12.2026 17:00', '9 PM - 10 PM', '10h30 - 11h30', '16:00-17:00',
       '4:00-5:00 PM', '10:00am-11:00am', '9h-17h', '9h–17h', '16h 17h', '08:00-12:00', '09:00:00-12:00:00',
       '10:00 -11:00', '3pm 4pm', "9\u00A0pm 10\u00A0pm", '20261209T090000Z/20261209T170000Z',].each do |text|
        expect(subject.resolve(text)).to eq(text)
        expect(subject.valid?(subject.resolve(text))).to be_falsey
      end
    end

    it 'should leave a range whose other end is a bare number as it is for validation to refuse' do
      ['9h–18', '9h-17', '9:00-17', '10am-2', '9-17h', '9-5pm', '8–10am', '1-2 pm', '9h~18', '9h〜18', '9h～18', '9—5pm',
       '9/5pm',].each do |text|
        expect(subject.resolve(text)).to eq(text)
        expect(subject.valid?(subject.resolve(text))).to be_falsey
      end
    end

    it 'should leave a range that starts with a dotted time as it is for validation to refuse' do
      ['9.30-5pm', '8.30-17h', '9.30 - 17:00', '9.30-11 am'].each do |text|
        expect(subject.resolve(text)).to eq(text)
        expect(subject.valid?(subject.resolve(text))).to be_falsey
      end
    end

    it 'should leave a row, a list or a date for the type check to refuse' do
      [{ 'Start At' => '01.12.2026 16:00' }, ['16:00'], Date.new(2026, 12, 1)].each do |value|
        expect(subject.resolve(value)).to equal(value)
      end
    end

    it 'should read a symbol, true, false or nothing as its text' do
      expect([:'10:00', true, false, nil].map { |value| subject.resolve(value) }).to eq(['10:00', 'true', 'false', ''])
    end
  end

  describe 'valid?' do
    %w[0:0 4:04 04:04 23:59 23:59:0 23:59:59 23:59:59.1234 24:00 24:00:00 24:00:00.000].each do |valid_value|
      it "should accept '#{valid_value}' as valid" do
        expect(subject.valid?(valid_value)).to be_truthy
      end
    end

    %w[:0 0: 4:60 25:04 00:04:60 23:59:59. 24:01 24:30 24:00:01 24:00:00.5].each do |valid_value|
      it "should reject '#{valid_value}' as invalid" do
        expect(subject.valid?(valid_value)).to be_falsey
      end
    end
  end
end
