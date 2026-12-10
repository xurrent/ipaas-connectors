require 'spec_helper'

describe IPaaS::Connector::CoreExt::IsTrue do
  describe 'Object#is_true?' do
    it 'is true for true, the number 1 and the words for yes in any case' do
      [true, 1, 'true', 'TRUE', 'True', 't', 'T', 'yes', 'YES', 'Yes', 'y', 'Y', '1', "true\n"].each do |value|
        expect(value.is_true?).to be(true), value.inspect
      end
    end

    it 'is false for false, nil, the number 0 and the words for no in any case' do
      [false, nil, 0, 'false', 'FALSE', 'f', 'F', 'no', 'NO', 'No', 'n', 'N', '0'].each do |value|
        expect(value.is_true?).to be(false), value.inspect
      end
    end

    it 'raises for other text, quoting it untrimmed' do
      { 'on' => 'on', 'S3CRET' => 'S3CRET', ' true ' => ' true ' }.each do |text, quoted|
        expect { text.is_true? }.to raise_error(ArgumentError, "Can't convert string value #{quoted} to boolean")
      end
    end

    it 'raises for empty or blank text' do
      ['', '  '].each do |text|
        expect { text.is_true? }.to raise_error(ArgumentError, "Can't convert empty string to boolean")
      end
    end

    it 'raises for other numbers and other types' do
      expect { 2.is_true? }.to raise_error(ArgumentError, "Can't convert number value 2 to boolean")
      expect { 1.0.is_true? }.to raise_error(ArgumentError, "Can't convert type Float to boolean")
      expect { {}.is_true? }.to raise_error(ArgumentError, "Can't convert type Hash to boolean")
    end
  end
end
