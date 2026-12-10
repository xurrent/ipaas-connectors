require 'spec_helper'

describe IPaaS::Connector::CoreExt::Where do
  describe 'Array#where' do
    def matches(list, conditions)
      list.where(conditions)
    end

    describe 'the list it filters' do
      it 'keeps the rows whose fields equal the condition, case-sensitively' do
        rows = [{ 'id' => 'Raum', 'value' => 'A' }, { 'id' => 'raum' }, { 'id' => 'Raum2' }]
        expect(rows.where('id' => 'Raum')).to eq([{ 'id' => 'Raum', 'value' => 'A' }])
        expect(rows.where('id' => 'RAUM')).to eq([])
      end

      it 'returns an empty list when the first item is not a hash' do
        [nil, [1], 'abc', 1].each do |first|
          expect(matches([first, { 'a' => 1 }], 'a' => 1)).to eq([])
        end
        expect(matches([], 'a' => 1)).to eq([])
      end

      it 'keeps every row when there are no conditions' do
        rows = [{ 'a' => 1 }, nil, 'x']
        expect(rows.where).to eq(rows)
        expect(matches(rows, {})).to eq(rows)
        expect(matches(rows, nil)).to eq(rows)
      end

      it 'reads later items with [], so text that contains the value matches and nil reads as nil' do
        expect(matches([{ 'a' => 1 }, nil], 'a' => 1)).to eq([{ 'a' => 1 }])
        expect(matches([{ 'a' => 1 }, 'x'], 'a' => 1)).to eq([{ 'a' => 1 }])
        expect(matches([{ 'a' => 'a' }, 'a'], 'a' => 'a')).to eq([{ 'a' => 'a' }, 'a'])
        expect(matches([{ 'a' => 1 }, nil], 'a' => nil)).to eq([nil])
      end

      it 'raises when a later item cannot be read with a text key' do
        expect { matches([{ 'a' => 1 }, 5], 'a' => 1) }
          .to raise_error(TypeError, 'no implicit conversion of String into Integer')
      end

      it 'checks the conditions in order and stops at the first that fails' do
        expect(matches([{ 'a' => 1, 'n' => nil }], 'a' => 2, 'n >' => 1)).to eq([])
        expect { matches([{ 'a' => 1, 'n' => nil }], 'a' => 1, 'n >' => 1) }
          .to raise_error(ArgumentError, "The 'n' is nil")
      end
    end

    describe 'field names' do
      it 'looks a key up as written, so either spelling finds step data, which has indifferent access' do
        step_data = [{ 'id' => 'x' }.with_indifferent_access]
        expect(matches(step_data, id: 'x')).to eq(step_data)
        expect(matches(step_data, 'id' => 'x')).to eq(step_data)
        expect(matches([{ 'id' => 'x' }], id: 'x')).to eq([])
        expect(matches([{ a: 1 }], 'a' => 1)).to eq([])
        expect(matches([{ a: 1 }], a: 1)).to eq([{ a: 1 }])
      end

      it 'reads a dotted name as nested fields, so a key containing the dot is not found' do
        expect(matches([{ 'entry' => { 'col1' => 'HP' } }], 'entry.col1' => 'HP').size).to eq(1)
        expect(matches([{ 'entry.col1' => 'HP' }], 'entry.col1' => 'HP')).to eq([])
        expect(matches([{ 'a' => { 'b' => { 'c' => 1 } } }], 'a.b.c' => 1).size).to eq(1)
        lookup_output = [{ 'entry' => { 'col1' => 'HP-200' } }.with_indifferent_access]
        expect(matches(lookup_output, 'entry.col1': /HP/).size).to eq(1)
      end

      it 'reads each level with [] and stops at nil' do
        expect(matches([{ 'a' => 'abc' }], 'a.b' => 'b').size).to eq(1)
        expect(matches([{ 'a' => nil }], 'a.b' => nil).size).to eq(1)
        expect(matches([{ 'a' => 'x' }], 'a.b' => 'x')).to eq([])
      end

      it 'raises when the path runs through a list' do
        expect { matches([{ 'a' => [1] }], 'a.b' => 1) }
          .to raise_error(TypeError, 'no implicit conversion of String into Integer')
      end

      it 'keeps spaces that are not followed by an operator as part of the name' do
        expect(matches([{ 'a b' => 1 }], 'a b' => 1).size).to eq(1)
      end
    end

    describe 'a plain value' do
      it 'matches nil to nil and to a missing field, but not to empty text' do
        rows = [{ 'a' => nil }, { 'b' => 1 }, { 'a' => '' }]
        expect(matches(rows, 'a' => nil)).to eq([{ 'a' => nil }, { 'b' => 1 }])
        expect(matches(rows, 'a' => '')).to eq([{ 'a' => '' }])
      end

      it 'does not match true to the text true' do
        expect(matches([{ 'a' => 'true' }], 'a' => true)).to eq([])
        expect(matches([{ 'a' => true }], 'a' => true).size).to eq(1)
      end

      it 'compares numeric text with a number as a number' do
        pairs = {
          '1' => 1, '1.0' => 1, '01' => 1, ' 1' => 1, '1e0' => 1, '1_000' => 1000, '1.50' => 1.5, '2' => 2.0,
          '0x1A' => 0, '1.' => 1, "abc\n12" => 0,
        }
        pairs.each do |text, number|
          expect(matches([{ 'v' => text }], 'v' => number).size).to eq(1), "#{text.inspect} vs #{number}"
          expect(matches([{ 'v' => number }], 'v' => text).size).to eq(1), "#{number} vs #{text.inspect}"
        end
      end

      it 'does not treat other text as a number' do
        { '1.5' => 1, '0x1A' => 26, '1,5' => 1, 'abc' => 0, '' => 0, ' ' => 0 }.each do |text, number|
          expect(matches([{ 'v' => text }], 'v' => number)).to eq([]), "#{text.inspect} vs #{number}"
        end
        expect(matches([{ 'v' => nil }], 'v' => 0)).to eq([])
      end

      it 'compares text with text as text' do
        expect(matches([{ 'v' => '01' }], 'v' => '1')).to eq([])
      end
    end

    describe 'a list or range value' do
      it 'matches a field equal to one of its items, without number conversion' do
        expect(matches([{ 'id' => 1 }, { 'id' => 2 }], 'id' => ['1'])).to eq([])
        expect(matches([{ 'a' => 'x' }], 'a' => [nil, 'x']).size).to eq(1)
        expect(matches([{ 'a' => 3 }, { 'a' => 7 }], 'a' => (1..5))).to eq([{ 'a' => 3 }])
      end

      it 'raises for a row whose field is missing or nil' do
        expect { matches([{ 'a' => 'x' }, { 'a' => nil }], 'a' => ['x']) }
          .to raise_error(ArgumentError, "Can't compare 'a' with nil")
        expect { matches([{ 'a' => 'x' }, { 'b' => 1 }], 'a' => (1..5)) }
          .to raise_error(ArgumentError, "Can't compare 'a' with nil")
      end
    end

    describe 'a regular expression' do
      it 'matches text, keeping its flags' do
        expect(matches([{ 'a' => 'Abc' }, { 'a' => 'xyz' }], 'a' => /abc/i)).to eq([{ 'a' => 'Abc' }])
      end

      it 'raises for a field that is missing or nil, naming the field' do
        expect { matches([{ 'entry' => {} }], 'entry.col1' => /HP/) }
          .to raise_error(ArgumentError, "The 'entry.col1' is nil")
      end

      it 'raises for a field that is not text' do
        expect { matches([{ 'a' => 15 }], 'a' => /1/) }.to raise_error(NoMethodError, /match\?/)
      end
    end

    describe 'operators' do
      it 'compares with == and != as plain values, also for a list or a regular expression' do
        rows = [{ 'a' => 'x' }, { 'a' => 'y' }]
        expect(matches(rows, 'a ==' => 'x')).to eq([{ 'a' => 'x' }])
        expect(matches(rows, 'a ==' => ['x'])).to eq([])
        expect(matches(rows, 'a ==' => /x/)).to eq([])
        expect(matches(rows, 'a !=' => 'x')).to eq([{ 'a' => 'y' }])
        expect(matches(rows, 'a !=' => ['x'])).to eq(rows)
        expect(matches(rows, 'a !=' => /x/)).to eq(rows)
      end

      it 'reads a missing field as nil for == and !=' do
        expect(matches([{ 'a' => 'x' }, { 'b' => 2 }], 'a ==' => nil)).to eq([{ 'b' => 2 }])
        expect(matches([{ 'a' => nil }, { 'b' => 2 }], 'a !=' => nil)).to eq([])
        expect(matches([{ 'a' => 'x' }, { 'b' => 1 }], 'a !=' => 'x')).to eq([{ 'b' => 1 }])
      end

      it 'converts numeric text for == and !=' do
        expect(matches([{ 'id' => 1 }], 'id ==' => '1').size).to eq(1)
        expect(matches([{ 'id' => 1 }], 'id !=' => '1')).to eq([])
      end

      it 'orders numbers and numeric text as numbers, and text as text' do
        expect(matches([{ 'n' => 5 }, { 'n' => 10 }], 'n >' => '6')).to eq([{ 'n' => 10 }])
        expect(matches([{ 'n' => '5' }], 'n >' => 2).size).to eq(1)
        expect(matches([{ 'n' => '5' }, { 'n' => '10' }], 'n >' => '6')).to eq([])
        expect(matches([{ 'n' => 1 }, { 'n' => 2 }, { 'n' => 3 }], 'n >=' => 2, 'n <=' => 2)).to eq([{ 'n' => 2 }])
        expect(matches([{ 'n' => 1 }, { 'n' => 2 }], 'n <' => 2)).to eq([{ 'n' => 1 }])
      end

      it 'needs no space before the operator' do
        expect(matches([{ 'a' => 5 }], 'a>' => 2).size).to eq(1)
      end

      it 'raises for a missing or nil value on either side of an ordering' do
        expect { matches([{ 'n' => nil }], 'n <' => 1) }.to raise_error(ArgumentError, "The 'n' is nil")
        expect { matches([{ 'm' => 1 }], 'n >=' => 1) }.to raise_error(ArgumentError, "The 'n' is nil")
        expect { matches([{ 'n' => 5 }], 'n >' => nil) }.to raise_error(ArgumentError, "Can't compare 'n' with nil")
      end

      it 'raises when text that is not a number is ordered against a number' do
        expect { matches([{ 'n' => 'abc' }], 'n >' => 1) }
          .to raise_error(ArgumentError, 'comparison of String with 1 failed')
      end

      it 'raises for an operator it does not know' do
        expect { matches([{ 'a' => 1 }], 'a =' => 1) }.to raise_error(ArgumentError, "Unknown operator '=' in 'a ='")
        expect { matches([{ 'a' => 1 }], 'a !' => 1) }.to raise_error(ArgumentError, "Unknown operator '!' in 'a !'")
      end
    end
  end
end
