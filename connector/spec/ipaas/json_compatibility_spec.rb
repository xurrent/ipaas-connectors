require 'spec_helper'
require 'stringio'

describe IPaaS::JsonCompatibility do
  let(:repeated_key) { '{"a":1,"a":2}' }
  let(:binary_text) { 'José'.b }
  let(:mixed_keys) { { 'id' => 1, id: 2 } }
  let(:relabel_log) { /\AJSON relabelled 2 BINARY strings as UTF-8 in \d+\.\d ms at #{Regexp.escape(__FILE__)}:\d+/ }

  describe 'json 3 without the patch' do
    def json3_parse(source)
      JSON.method(:parse).super_method.call(source)
    end

    def json3_generate(value)
      JSON::State.method(:generate).super_method.call(value, nil, nil)
    end

    it 'refuses a repeated key and a comment when reading' do
      expect { json3_parse(repeated_key) }.to raise_error(JSON::ParserError, /duplicate key/)
      expect { json3_parse('{/* note */"a":1}') }.to raise_error(JSON::ParserError)
    end

    it 'refuses BINARY text, and a hash that holds both "id" and :id or "1" and 1, when writing' do
      expect { json3_generate('a' => binary_text) }.to raise_error(JSON::GeneratorError)
      expect { json3_generate(mixed_keys) }.to raise_error(JSON::GeneratorError, /duplicate key/)
      expect { json3_generate('1' => 1, 1 => 2) }.to raise_error(JSON::GeneratorError, /duplicate key/)
    end
  end

  describe 'reading JSON' do
    it 'keeps the last value of a repeated key, and refuses it when asked to be strict' do
      expect(JSON.parse(repeated_key)).to eq('a' => 2)
      expect { JSON.parse(repeated_key, allow_duplicate_key: false) }.to raise_error(JSON::ParserError)
    end

    it 'keeps the last value of a repeated key through every entry point that parses' do
      expect(JSON.parse!(repeated_key)).to eq('a' => 2)
      expect(JSON.load(repeated_key)).to eq('a' => 2) # rubocop:disable Security/JSONLoad
      expect(JSON(repeated_key)).to eq('a' => 2)
      expect(JSON[repeated_key]).to eq('a' => 2)
      expect(ActiveSupport::JSON.decode(repeated_key)).to eq('a' => 2)
    end

    it 'accepts /* */ comments' do
      expect(JSON.parse('{/* note */"a":1}')).to eq('a' => 1)
    end

    it 'accepts options given as a positional hash, alone or beside keywords' do
      expect(JSON.parse('{"a":1}', { symbolize_names: true })).to eq(a: 1)
      expect(JSON.parse('{"a":1}', { symbolize_names: true }, freeze: true)).to be_frozen
    end

    it 'still refuses a lone surrogate escape, which no option brings back' do
      expect { JSON.parse('{"note":"ab\udc00"}') }.to raise_error(JSON::ParserError, /surrogate/)
    end
  end

  describe 'option names json 3 does not know' do
    it 'raises ArgumentError for them when reading and writing' do
      expect { JSON.parse('{}', quirks_mode: true) }.to raise_error(ArgumentError, /quirks_mode/)
      expect { JSON.parse('{}', create_additions: true) }.to raise_error(ArgumentError, /create_additions/)
      expect { JSON.generate({}, quirks_mode: true) }.to raise_error(ArgumentError, /quirks_mode/)
    end
  end

  describe 'writing a hash that holds both "id" and :id' do
    it 'writes both keys with JSON.generate, JSON.dump and to_json' do
      expect(JSON.generate(mixed_keys)).to eq('{"id":1,"id":2}')
      expect(JSON.dump(mixed_keys)).to eq('{"id":1,"id":2}')
      expect(mixed_keys.to_json).to eq('{"id":1,"id":2}')
    end

    it 'writes both keys of a hash that holds "1" and 1' do
      expect(JSON.generate('1' => 1, 1 => 2)).to eq('{"1":1,"1":2}')
      expect({ '1' => 1, 1 => 2 }.to_json).to eq('{"1":1,"1":2}')
    end

    it 'refuses them when asked to be strict, without a retry' do
      expect(IPaaS::JsonCompatibility::Relabelling).not_to receive(:new)

      expect { JSON.generate(mixed_keys, allow_duplicate_key: false) }
        .to raise_error(JSON::GeneratorError, /duplicate key/)
    end
  end

  describe 'writing BINARY text that holds valid UTF-8' do
    it 'writes it with JSON.generate, JSON.pretty_generate, JSON.dump and JSON[]' do
      expect(JSON.generate('a' => binary_text)).to eq('{"a":"José"}')
      expect(JSON.pretty_generate('a' => binary_text)).to eq(%({\n  "a": "José"\n}))
      expect(JSON.dump('a' => binary_text)).to eq('{"a":"José"}')
      expect(JSON['a' => binary_text]).to eq('{"a":"José"}')
    end

    it 'writes every BINARY text in the value: hash keys, array items, frozen text and text reached twice' do
      shared = [binary_text.dup.freeze]
      value = { binary_text => shared, 'second' => shared, 'other' => 'Zoë'.b }

      expect(JSON.generate(value)).to eq('{"José":["José"],"second":["José"],"other":"Zoë"}')
      expect(value.keys.first.encoding).to eq(Encoding::BINARY)
    end

    it 'writes each object whose to_s is BINARY text as that text' do
      value = { 'error' => RuntimeError.new("Bad: #{'Café'.b}"), 'Zoë'.b.to_sym => binary_text.to_sym }

      expect(JSON.generate(value)).to eq('{"error":"Bad: Café","Zoë":"José"}')
    end

    it 'keeps a BINARY key apart from a UTF-8 key with the same bytes' do
      expect(JSON.generate(binary_text => 1, 'José' => 2)).to eq('{"José":1,"José":2}')
    end

    it 'writes Base64.decode64 output, which procs may call' do
      decoded = Base64.decode64(Base64.strict_encode64('café'))

      expect(JSON.generate('text' => decoded)).to eq('{"text":"café"}')
    end

    it 'logs one line per write that relabels, with the count and the call site but not the text' do
      expect(IPaaS.default_logger).to receive(:warn).with(relabel_log).once

      JSON.generate('a' => binary_text, 'b' => 'Zoë'.b, 'c' => 'plain'.b)
    end

    it 'leaves text in another encoding for json to convert' do
      latin1 = 'Ã©'.encode(Encoding::ISO_8859_1)

      expect(JSON.generate('a' => binary_text, 'b' => latin1)).to eq('{"a":"José","b":"Ã©"}')
      expect(JSON::Coder.new.dump('a' => binary_text, 'b' => latin1)).to eq('{"a":"José","b":"Ã©"}')
    end

    it 'writes valid text without copying the value or logging' do
      expect(IPaaS::JsonCompatibility::Relabelling).not_to receive(:new)
      expect(IPaaS.default_logger).not_to receive(:warn)

      expect(JSON.generate('a' => 'plain')).to eq('{"a":"plain"}')
    end

    it 'refuses BINARY text that is not valid UTF-8, without a retry' do
      expect(IPaaS::JsonCompatibility::Relabelling).not_to receive(:new)

      expect { JSON.generate('a' => "\xE9".b) }.to raise_error(JSON::GeneratorError)
    end

    it 'raises NestingError on a hash that holds BINARY text and itself' do
      cyclic = { 'name' => binary_text }
      cyclic['self'] = cyclic

      expect { JSON.generate(cyclic) }.to raise_error(JSON::NestingError)
    end
  end

  describe 'a write error that is not about BINARY text' do
    it 'raises it as json 3 does, without a retry' do
      expect(IPaaS::JsonCompatibility::Relabelling).not_to receive(:new)

      expect { JSON.generate('a' => Float::NAN) }.to raise_error(JSON::GeneratorError, /NaN not allowed/)
    end
  end

  describe 'JSON.dump' do
    it 'writes into an IO once, with nothing left from the refused first try, and returns the IO' do
      io = StringIO.new
      value = { 'long' => 'x' * 100_000, 'name' => binary_text }

      expect(JSON.dump(value, io)).to be(io)
      expect(io.string).to eq(%({"long":"#{'x' * 100_000}","name":"José"}))
    end

    it 'takes options and a depth limit the way json does' do
      deep = 150.times.reduce(1) { |inner, _| [inner] }
      io = StringIO.new
      JSON.dump({ 'a' => 1 }, io, { space: ' ' })

      expect(io.string).to eq('{"a": 1}')
      expect(JSON.dump(deep, max_nesting: false).count('[')).to eq(150)
      expect { JSON.dump([[[1]]], 2) }.to raise_error(JSON::NestingError)
    end
  end

  describe 'JSON::Coder' do
    it 'keeps the last value of a repeated key and accepts comments, and a caller can still ask for strict' do
      expect(JSON::Coder.new.load('{/* note */"a":1,"a":2}')).to eq('a' => 2)
      expect { JSON::Coder.new(allow_duplicate_key: false).load(repeated_key) }.to raise_error(JSON::ParserError)
    end

    it 'writes a hash that holds both "id" and :id' do
      expect(JSON::Coder.new.dump(mixed_keys)).to eq('{"id":1,"id":2}')
    end

    it 'relabels each BINARY text as it is reached, keys included, without copying the value' do
      expect(IPaaS::JsonCompatibility::Relabelling).not_to receive(:new)

      expect(JSON::Coder.new.dump(binary_text => [binary_text], 'b' => 'Zoë'.b.to_sym))
        .to eq('{"José":["José"],"b":"Zoë"}')
      expect(JSON::Coder.new.generate('a' => binary_text)).to eq('{"a":"José"}')
    end

    it 'logs one line per dump that relabels, with the count and the call site but not the text' do
      expect(IPaaS.default_logger).to receive(:warn).with(relabel_log).once

      JSON::Coder.new.dump('a' => binary_text, 'b' => 'Zoë'.b)
    end

    it 'logs nothing for a dump that relabels nothing' do
      expect(IPaaS.default_logger).not_to receive(:warn)

      JSON::Coder.new.dump('a' => 'plain')
    end

    it 'counts a dump made inside another dump on its own' do
      inner = Struct.new(:text) { def as_json(*) = JSON.parse(JSON::Coder.new.dump('inner' => text)) }.new('Zoë'.b)
      expect(IPaaS.default_logger).to receive(:warn).with(/relabelled 1 BINARY strings/).ordered
      expect(IPaaS.default_logger).to receive(:warn).with(/relabelled 2 BINARY strings/).ordered

      expect(JSON::Coder.new { |value, _is_key| value.as_json }.dump(['José'.b, 'Café'.b, inner]))
        .to eq('["José","Café",{"inner":"Zoë"}]')
    end

    it 'hands every other value to the as_json given as a block or an option, and refuses it without one' do
      thing = Object.new
      as_json = ->(value, _is_key) { value.equal?(thing) ? 'thing' : value }

      expect(JSON::Coder.new(&as_json).dump('a' => thing)).to eq('{"a":"thing"}')
      expect(JSON::Coder.new(as_json: as_json).dump('a' => thing)).to eq('{"a":"thing"}')
      expect { JSON::Coder.new.dump('a' => thing) }.to raise_error(JSON::GeneratorError, /Object not allowed/)
    end

    it 'writes BINARY text with to_json and ActiveSupport::JSON.encode, which render json: uses' do
      record = Struct.new(:name) { def as_json(*) = { 'name' => name } }.new(binary_text)

      expect({ 'record' => record }.to_json).to eq('{"record":{"name":"José"}}')
      expect(ActiveSupport::JSON.encode(binary_text => binary_text)).to eq('{"José":"José"}')
    end
  end
end
