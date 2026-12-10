require 'spec_helper'

describe IPaaS::Job::MemoryStore do
  let(:store) { described_class.new }

  describe 'write' do
    it 'stores BINARY text that holds valid UTF-8 and a hash that holds both "id" and :id' do
      store.write('foo', { 'name' => 'José'.b, 'id' => 1, id: 2 })

      expect(store.read('foo')).to eq('name' => 'José', 'id' => 2)
    end
  end

  describe 'delete' do
    it 'removes an existing key and returns true, not the deleted value' do
      store.write('foo', 'bar')

      expect(store.delete('foo')).to be(true)
      expect(store.read('foo')).to be_nil
    end

    it 'returns false, not nil, when there is no such key' do
      store.write('other', 'kept')

      expect(store.delete('foo')).to be(false)
      expect(store.read('other')).to eq('kept')
    end
  end

  describe 'key length' do
    let(:store) { described_class.new(namespace: 'ns') }
    let(:longest_key_length) { IPaaS::Job::Store::MAX_NAMESPACED_KEY_LENGTH - 'ns:'.length }

    it 'reads, writes and deletes a key that fills the limit together with its namespace' do
      key = 'é' * longest_key_length

      store.write(key, 'kept')
      expect(store.read(key)).to eq('kept')
      expect(store.delete(key)).to be(true)
    end

    it 'refuses a key one character longer on read, write and delete before it reaches the cache' do
      key = 'k' * (longest_key_length + 1)
      message = "A store key in this namespace can be at most #{longest_key_length} characters; " \
                "this one has #{longest_key_length + 1}."
      expect(store.store).not_to receive(:read)
      expect(store.store).not_to receive(:write)
      expect(store.store).not_to receive(:delete)

      expect { store.write(key, 'value') }.to raise_error(IPaaS::Job::KeyTooLong, message)
      expect { store.read(key) }.to raise_error(IPaaS::Job::KeyTooLong, message)
      expect { store.delete(key) }.to raise_error(IPaaS::Job::KeyTooLong, message)
    end

    it 'gives a key without a namespace the whole limit' do
      unnamespaced = described_class.new
      key = 'k' * IPaaS::Job::Store::MAX_NAMESPACED_KEY_LENGTH

      unnamespaced.write(key, 'kept')
      expect(unnamespaced.read(key)).to eq('kept')
      expect { unnamespaced.read("#{key}k") }.to raise_error(IPaaS::Job::KeyTooLong)
    end

    it 'measures a key that is not a String by its text' do
      store.write(10**(longest_key_length - 1), 'kept')

      expect(store.read(10**(longest_key_length - 1))).to eq('kept')
      expect { store.read(10**longest_key_length) }.to raise_error(IPaaS::Job::KeyTooLong)
    end
  end
end
