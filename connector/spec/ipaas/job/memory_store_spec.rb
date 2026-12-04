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
end
