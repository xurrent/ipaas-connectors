require 'spec_helper'

describe IPaaS::Job::Encryption do
  class TestContext
    include IPaaS::Job::Context
  end

  let(:context) { TestContext.new }

  let(:schema) do
    IPaaS::Connector::Schema.new('reference')
  end

  class MyTestKeyProvider < IPaaS::Encryption::TestKeyProvider
    def secret
      'y' * 32
    end
  end

  let(:encryptor) do
    IPaaS::Encryption::Encryptor.new(MyTestKeyProvider.new)
  end

  describe 'decrypt_secret_string' do
    it 'decrypts secret string objects' do
      obj = context.send(:make_secret_string, 'foo')
      expect(obj.encrypted).not_to eq('foo')
      expect(context.decrypt_secret_string(obj)).to eq('foo')
      expect(obj.decrypt).to eq('foo')
    end

    it 'decrypts encrypted strings' do
      obj = context.send(:make_secret_string, 'foo')
      expect(obj.encrypted).not_to eq('foo')
      expect(context.decrypt_secret_string(obj.encrypted)).to eq('foo')
    end

    it 'decrypts secret string objects that do not have an encryptor already' do
      obj = context.send(:make_secret_string, 'foo')
      obj.encryptor = nil
      expect(obj.encrypted).not_to eq('foo')
      expect { obj.decrypt }.to raise_error(RuntimeError)

      expect(context.decrypt_secret_string(obj)).to eq('foo')
    end

    it 'refuses a hashed credential, which cannot be decrypted' do
      credential = IPaaS::Encryption::HashedCredential.derive('a plaintext of at least 22 characters')

      expect { context.decrypt_secret_string(credential) }.to raise_error(
        IPaaS::Encryption::Errors::InvalidHashedCredential, 'Decrypting a hashed credential is not allowed.'
      )
    end
  end

  describe 'hash_with_encrypted_secrets' do
    it 'encrypts fields in the hash' do
      schema.field :foo, 'Foo', :nested do
        field :bar, 'Bar', :secret_string
        field :baz, 'Baz', :string
      end

      context.encryptor = encryptor
      result = context.send(:hash_with_encrypted_secrets, { foo: { bar: 'barry', baz: 'bazzy', quux: 'quuxxy' } },
                            schema)
      foo = result[:foo]
      expect(foo[:bar]).to be_a(IPaaS::Encryption::SecretString)
      expect(encryptor.decrypt(foo[:bar])).to eq('barry')

      # Decryption should fail with a different encryptor
      expect do
        IPaaS::Encryption::Encryptor.new.decrypt(foo[:bar])
      end.to raise_error(IPaaS::Encryption::Errors::Decryption)

      expect(foo[:baz]).to eq('bazzy')
      expect(foo[:quux]).to eq('quuxxy')
    end

    it 'encrypts fields in a hash with indifferent access' do
      schema.field :foo, 'Foo', :nested do
        field :bar, 'Bar', :secret_string
      end

      context.encryptor = encryptor
      result = context.send(:hash_with_encrypted_secrets, { foo: { bar: 'barry' } }.with_indifferent_access, schema)
      expect(encryptor.decrypt(result[:foo][:bar])).to eq('barry')
    end

    context 'on a Ruby action output holding a value the field check will reject' do
      let(:output) { {}.with_indifferent_access }

      def encrypt_on_worker_thread
        Thread.new do
          Thread.current.report_on_exception = false
          context.send(:hash_with_encrypted_secrets, output, schema)
        end.value
      end

      it 'does not overflow on a value that contains itself' do
        schema.field :data, 'Data', :any
        output[:data] = []
        output[:data] << output[:data]

        expect { encrypt_on_worker_thread }.not_to raise_error
      end

      it 'does not overflow on a value nested far too deeply' do
        schema.field :data, 'Data', :any
        output[:data] = []
        (IPaaS::Connector::Mapping::NestingCheck::MAX_DEPTH * 10).times.reduce(output[:data]) do |inner, _|
          [].tap { |deeper| inner << deeper }
        end

        expect { encrypt_on_worker_thread }.not_to raise_error
      end

      it 'does not overflow on an array field whose element contains itself, though it rebuilds the array' do
        schema.field :items, 'Items', :any, array: true
        output[:items] = [[]]
        output[:items].first << output[:items].first

        expect { encrypt_on_worker_thread }.not_to raise_error
      end

      it 'hands the value on as it is, for the field check to reject' do
        schema.field :data, 'Data', :any
        output[:data] = []
        output[:data] << output[:data]
        data = output[:data]

        expect(encrypt_on_worker_thread[:data]).to equal(data)
      end
    end

    it 'encrypts fields in arrays' do
      schema.field :foo, 'Foo', :nested, array: true do
        field :bar, 'Bar', :secret_string
        field :baz, 'Baz', :secret_string, array: true
        field :quux, 'Quux', :string, array: true
      end

      input = { foo: [
        { bar: 'bar1', baz: %w[baz1a baz1b], quux: ['quux1a'] },
        { bar: 'bar2', baz: [], quux: ['quux2a'] },
      ] }

      context.encryptor = encryptor
      result = context.send(:hash_with_encrypted_secrets, input, schema)

      foo = result[:foo]
      expect(foo.pluck(:bar).map { |f| encryptor.decrypt(f) }).to eq(%w[bar1 bar2])
      expect(foo.pluck(:baz).flatten.map { |f| encryptor.decrypt(f) }).to eq(%w[baz1a baz1b])
      expect(foo.pluck(:quux).flatten).to eq(%w[quux1a quux2a])
    end

    context 'against a schema with many secret fields' do
      before do
        schema.field :user_name, 'User name', :secret_string
        schema.field :assets, 'Assets', :nested, array: true do
          field :owner, 'Owner', :secret_string
          field :tags, 'Tags', :secret_string, array: true
          field :label, 'Label', :string
          field :users, 'Users', :nested, array: true do
            field :email, 'Email', :secret_string
          end
        end
        context.encryptor = encryptor
        allow(encryptor).to receive(:encrypt_all).and_call_original
      end

      let(:output) do
        { user_name: 'top', assets: [
          { owner: 'owner-1', tags: ['tag-1a', '', 'tag-1b'], label: 'label-1',
            users: [{ email: 'mail-1a' }, { email: nil }], },
          { owner: '', tags: [], label: 'label-2', users: [{ email: 'mail-2a' }] },
        ], }.with_indifferent_access
      end

      def decrypted(value)
        case value
        when IPaaS::Encryption::SecretString then [:secret, value.decrypt]
        when Hash then value.transform_values { |item| decrypted(item) }
        when Array then value.map { |item| decrypted(item) }
        else value
        end
      end

      it 'encrypts every secret value with one encrypt_all call and puts each back where its value came from' do
        result = context.send(:hash_with_encrypted_secrets, output, schema)

        expect(encryptor).to have_received(:encrypt_all).once
        expect(decrypted(result)).to eq(
          'user_name' => [:secret, 'top'],
          'assets' => [
            { 'owner' => [:secret, 'owner-1'], 'tags' => [[:secret, 'tag-1a'], [:secret, ''], [:secret, 'tag-1b']],
              'label' => 'label-1', 'users' => [{ 'email' => [:secret, 'mail-1a'] }, { 'email' => [:secret, nil] }], },
            { 'owner' => [:secret, ''], 'tags' => [], 'label' => 'label-2',
              'users' => [{ 'email' => [:secret, 'mail-2a'] }], },
          ]
        )
      end

      it 'keeps a value that is already a SecretString as the same object, sending only the others' do
        kept = IPaaS::Encryption::SecretString.new(encryptor.encrypt('kept'), encryptor)
        output[:assets].first[:owner] = kept

        result = context.send(:hash_with_encrypted_secrets, output, schema)

        expect(result[:assets].first[:owner]).to equal(kept)
        expect(encryptor).to have_received(:encrypt_all)
          .with(contain_exactly('top', 'tag-1a', '', 'tag-1b', 'mail-1a', nil, '', 'mail-2a'))
      end

      it 'encrypts a secret list in a record the output holds twice, though the other place declares the list any' do
        schema.field :private_record, 'Private record', :nested do
          field :tags, 'Tags', :secret_string, array: true
        end
        schema.field :copy, 'Copy', :nested do
          field :tags, 'Tags', :any, array: true
        end
        shared = { tags: ['tag-1a'] }

        result = context.send(:hash_with_encrypted_secrets, { private_record: shared, copy: shared }, schema)

        expect(decrypted(result[:private_record])).to eq(tags: [[:secret, 'tag-1a']])
        expect(result[:copy]).to equal(result[:private_record])
      end

      it 'leaves an output without secret values as it is, making no encrypt_all call' do
        result = context.send(:hash_with_encrypted_secrets, { label: 'plain' }, schema)

        expect(result).to eq(label: 'plain')
        expect(encryptor).not_to have_received(:encrypt_all)
      end

      it 'leaves a value that is not a Hash where records are expected, or not an Array where a list is, as it is' do
        malformed = { user_name: 'top', assets: [{ owner: 'owner-1', tags: 'tag-1a', users: ['not a record'] }] }

        result = context.send(:hash_with_encrypted_secrets, malformed, schema)

        expect(decrypted(result)).to eq(user_name: [:secret, 'top'],
                                        assets: [{ owner: [:secret, 'owner-1'], tags: 'tag-1a',
                                                   users: ['not a record'], }])
      end

      it 'fails the whole output on a value that is not text, putting no ciphertext back' do
        output[:assets].last[:owner] = 12

        expect { context.send(:hash_with_encrypted_secrets, output, schema) }.to raise_error(NoMethodError, /empty\?/)
        expect([output[:user_name], *output[:assets].first[:tags]].map { |value| value.try(:encrypted) }).to all(be_nil)
      end

      it 'encrypts a secret of a record the output holds twice once' do
        schema.field :requester, 'Requester', :nested do
          field :email, 'Email', :secret_string
        end
        schema.field :created_by, 'Created by', :nested do
          field :email, 'Email', :secret_string
        end
        person = { email: 'mail-1a' }

        result = context.send(:hash_with_encrypted_secrets, { requester: person, created_by: person }, schema)

        expect(encryptor).to have_received(:encrypt_all).once.with(['mail-1a'])
        expect(decrypted(result[:created_by])).to eq(email: [:secret, 'mail-1a'])
      end

      it "leaves the caller's lists as they are, a frozen one and one a plain field shares included" do
        schema.field :secret_tags, 'Secret tags', :secret_string, array: true
        schema.field :frozen_tags, 'Frozen tags', :secret_string, array: true
        schema.field :plain_tags, 'Plain tags', :string, array: true
        shared = ['tag-1a']
        frozen = ['tag-1b'].freeze

        result = context.send(:hash_with_encrypted_secrets,
                              { secret_tags: shared, frozen_tags: frozen, plain_tags: shared }, schema)

        expect(decrypted(result.slice(:secret_tags, :frozen_tags)))
          .to eq(secret_tags: [[:secret, 'tag-1a']], frozen_tags: [[:secret, 'tag-1b']])
        expect([result[:plain_tags], shared, frozen]).to eq([['tag-1a'], ['tag-1a'], ['tag-1b']])
      end
    end
  end
end
