require 'spec_helper'

describe IPaaS::Connector::Connection do
  let(:connector) do
    IPaaS::Connector::Connector.new('unique-connector-id') do
      helper :my_object_id do
        object_id
      end
      inbound_connection do
        config_schema do
          field :foo, 'Foo', :string,
                required: true,
                pattern: /\A[a-z]*\z/
        end
        validate do |request|
          unless request.params[:foo] == config[:foo]
            discard_trigger_event!("Request param 'foo' should equal '#{config[:foo]}'")
          end
        end
      end
      outbound_connection do
        config_schema do
          field :bar, 'Bar', :string,
                required: true
        end
        provision do
          log("Bar set to #{config[:bar]}")
        end
        deprovision do
          log("Bar removed for #{helpers.my_object_id}")
        end
        authenticate do |request|
          request.headers[:secret_key] = 'dangerously shared key'
        end
      end
    end
  end

  context 'inbound connection' do
    let(:connection_hash) do
      {
        uuid: 'connection_uuid',
        direction: :inbound,
        name: 'test inbound connection',
        description: 'Test description',
        connector: {
          uuid: connector.uuid,
        },
        config_mapping: [
          { field_id: :foo, fixed: 'barbie' },
        ],
      }
    end
    let(:connection) do
      IPaaS::Connector::Connection.parse(connection_hash)
    end

    it 'should define inbound?' do
      expect(connection.inbound?).to be_truthy
      expect(connection.outbound?).to be_falsey
    end

    it 'should define to_h' do
      expect(connection.to_h).to eq(connection_hash)
    end

    it 'should define to_h_ref' do
      expect(connection.to_h_ref).to eq({ uuid: 'connection_uuid' })
    end

    context 'validation' do
      it 'should be valid' do
        expect(connection).to be_valid
      end

      it 'should validate the given value is a hash' do
        expect do
          IPaaS::Connector::Connection.parse([1, 2])
        end.to raise_error('Connection must be a hash.')
      end

      it 'should validate name is required' do
        expect(connection.name).to eq('test inbound connection')
        connection.name = nil
        expect(connection).not_to be_valid
        expect(connection.errors[:name]).to eq(["can't be blank."])
      end

      it 'should validate direction is required' do
        expect(connection.direction).to eq(:inbound)
        connection.direction = nil
        expect(connection).not_to be_valid
        expect(connection.errors[:direction]).to include("can't be blank.")
      end

      it 'should validate direction is correct' do
        connection.direction = :foo
        expect(connection).not_to be_valid
        expect(connection.errors[:direction]).to include('must be one of "inbound", "outbound".')
      end

      it 'should validate the config' do
        invalid_connection = IPaaS::Connector::Connection.parse(
          {
            direction: 'inbound',
            name: 'test inbound connection',
            connector: {
              uuid: connector.uuid,
            },
          }.to_yaml
        )
        expect(invalid_connection).not_to be_valid
        expect(invalid_connection.errors[:config_mapping]).to include("invalid: Field 'foo' is required.")
      end

      it 'should validate the config mapping' do
        invalid_connection = IPaaS::Connector::Connection.parse(
          {
            direction: 'inbound',
            name: 'test inbound connection',
            connector: {
              uuid: connector.uuid,
            },
            config_mapping: [
              { field_id: 'foo', proc: 'unknown(3)' },
            ],
          }.to_yaml
        )
        expect(invalid_connection).not_to be_valid
        message = "(foo) invalid: Proc invalid: Method 'unknown' not allowed."
        expect(invalid_connection.errors[:config_mapping]).to include(message)
      end

      it 'should not accept call to provision when config is invalid' do
        invalid_connection = IPaaS::Connector::Connection.parse(
          {
            direction: 'inbound',
            name: 'test inbound connection',
            connector: {
              uuid: connector.uuid,
            },
          }.to_yaml
        )
        expect do
          invalid_connection.provision
        end.to raise_error('Cannot provision connection when the config is invalid.')
        expect(invalid_connection.errors[:config_mapping]).to include("invalid: Field 'foo' is required.")
      end
    end

    context 'uuid' do
      it 'should take the given UUID' do
        expect(connection.uuid).to eq('connection_uuid')
      end

      it 'should generate a UUID when none is provided' do
        allow(SecureRandom).to receive(:uuid_v7) { 'foo-uuid' }
        uuid_connection = IPaaS::Connector::Connection.parse({ direction: 'inbound', name: 'foo' })
        expect(uuid_connection.uuid).to eq('foo-uuid')
      end
    end

    context 'validate_request' do
      it 'should discard the trigger event' do
        request = double
        expect(request).to receive(:params) { { foo: 'not barbie' } }
        expect do
          connection.validate_request(request)
        end.to raise_error(IPaaS::Job::DiscardTriggerEvent, "Request param 'foo' should equal 'barbie'")
      end

      it 'should accept the job' do
        request = double
        expect(request).to receive(:params) { { foo: 'barbie' } }
        expect do
          connection.validate_request(request)
        end.not_to raise_error
      end

      context 'with a hashed credential mapped to an auth setting' do
        let(:auth_connector) do
          IPaaS::Connector::Connector.new('hashed-credential-auth-connector') do
            inbound_connection do
              api_key_validator
              basic_auth_validator
            end
          end
        end
        let(:auth_connection) do
          IPaaS::Connector::Connection.parse(
            {
              direction: 'inbound',
              name: 'hashed credential connection',
              connector: { uuid: auth_connector.uuid },
              config_mapping: config_mapping,
            },
            resolve: false,
          ).tap do |connection|
            credential = IPaaS::Encryption::HashedCredential.derive('a plaintext of at least 22 characters')
            connection.solution = double(environment: { credential_variable: credential })
          end
        end
        let(:request) do
          headers = { 'HTTP_AUTHORIZATION' => "Basic #{Base64.strict_encode64('john:secret')}" }
          Rack::Request.new(Rack::MockRequest.env_for('https://ipaas.xurrent.com/example', headers))
        end
        let(:refusal) { "The inbound connection is set up incorrectly. #{reason}" }
        let(:group_reason) { "Reading a hashed credential with '[]' is not allowed." }

        context 'for the whole API key group' do
          let(:config_mapping) { [{ field_id: 'api_key', variable: 'credential_variable' }] }
          let(:reason) { group_reason }

          it 'fails the job with a setup refusal' do
            expect { auth_connection.validate_request(request) }.to raise_error(IPaaS::Job::FailJob, refusal)
          end
        end

        context 'for the whole basic auth group' do
          let(:config_mapping) { [{ field_id: 'basic_auth', variable: 'credential_variable' }] }
          let(:reason) { group_reason }

          it 'fails the job with a setup refusal' do
            expect { auth_connection.validate_request(request) }.to raise_error(IPaaS::Job::FailJob, refusal)
          end
        end

        context 'for the basic auth password' do
          let(:config_mapping) do
            [{
              field_id: 'basic_auth',
              nested: [
                { field_id: 'username', fixed: 'john' },
                { field_id: 'password', variable: 'credential_variable' },
              ],
            }]
          end
          let(:reason) { 'Decrypting a hashed credential is not allowed.' }

          it 'fails the job with a setup refusal' do
            expect { auth_connection.validate_request(request) }.to raise_error(IPaaS::Job::FailJob, refusal)
          end

          it 'flags the mapping as a type mismatch' do
            mismatch = "Type of field 'password' invalid, expected IPaaS::Encryption::SecretString found " \
                       'IPaaS::Encryption::HashedCredential.'

            expect(auth_connection).not_to be_valid
            expect(auth_connection.errors[:config_mapping]).to include(a_string_including(mismatch))
          end
        end

        context 'for a secret the connector checks in its own validate' do
          let(:signature_connector) do
            IPaaS::Connector::Connector.new('hashed-credential-signature-connector') do
              inbound_connection do
                config_schema do
                  field :webhook_secret, 'Webhook secret', :secret_string, visibility: 'optional'
                end
                validate do |request|
                  secret = config[:webhook_secret]
                  next if secret.blank?

                  signature = request.headers['X-Signature']
                  fail_job!('Missing signature.') if signature.blank?
                  fail_job!('Invalid signature.') unless signature == decrypt_secret_string(secret)
                end
              end
            end
          end
          let(:signature_connection) do
            IPaaS::Connector::Connection.parse(
              {
                direction: 'inbound',
                name: 'signature connection',
                connector: { uuid: signature_connector.uuid },
                config_mapping: [{ field_id: 'webhook_secret', variable: 'credential_variable' }],
              },
              resolve: false,
            ).tap { |connection| connection.solution = double(environment: { credential_variable: stored_value }) }
          end

          context 'when the variable holds a hashed credential' do
            let(:stored_value) { IPaaS::Encryption::HashedCredential.derive('a plaintext of at least 22 characters') }
            let(:reason) { 'Decrypting a hashed credential is not allowed.' }

            it 'fails the job with a setup refusal' do
              signed = Rack::Request.new(Rack::MockRequest.env_for('https://ipaas.xurrent.com/example',
                                                                   'HTTP_X_SIGNATURE' => 'any'))
              expect { signature_connection.validate_request(signed) }.to raise_error(IPaaS::Job::FailJob, refusal)
            end
          end

          context 'when the stored value does not read as a hashed credential' do
            let(:stored_value) { IPaaS::Encryption::HashedCredential.new(salt: nil, hash: nil) }

            it 'still requires the signature' do
              unsigned = Rack::Request.new(Rack::MockRequest.env_for('https://ipaas.xurrent.com/example'))
              expect { signature_connection.validate_request(unsigned) }
                .to raise_error(IPaaS::Job::FailJob, 'Missing signature.')
            end
          end
        end
      end
    end

    it 'should define a self reference' do
      expect(connection.inbound_connection).to eq(connection)
      expect(connection.outbound_connection).to be_nil
    end
  end

  context 'outbound connection' do
    let(:connection) do
      IPaaS::Connector::Connection.parse(
        {
          uuid: 'connection_uuid',
          direction: 'outbound',
          name: 'test outbound connection',
          description: 'Test description',
          connector: {
            uuid: connector.uuid,
          },
          config_mapping: [
            { field_id: 'bar', proc: '"hi" + "gh"' },
            { field_id: 'proxy_server', proc: '{ host: "https://127.0.0.1:8080", username: "foo" }' },
          ],
        },
      )
    end

    it 'should define outbound?' do
      expect(connection.inbound?).to be_falsey
      expect(connection.outbound?).to be_truthy
    end

    context 'validation' do
      it 'should be valid' do
        expect(connection).to be_valid
      end

      it 'should validate the given value is a hash' do
        expect do
          IPaaS::Connector::Connection.parse([1, 2])
        end.to raise_error('Connection must be a hash.')
      end

      it 'should validate name is required' do
        expect(connection.name).to eq('test outbound connection')
        connection.name = nil
        expect(connection).not_to be_valid
        expect(connection.errors[:name]).to eq(["can't be blank."])
      end

      it 'should validate direction is required' do
        expect(connection.direction).to eq(:outbound)
        connection.direction = nil
        expect(connection).not_to be_valid
        expect(connection.errors[:direction]).to include("can't be blank.")
      end

      it 'should validate direction is correct' do
        connection.direction = :foo
        expect(connection).not_to be_valid
        expect(connection.errors[:direction]).to include('must be one of "inbound", "outbound".')
      end

      it 'should validate the config' do
        invalid_connection = IPaaS::Connector::Connection.parse(
          {
            direction: 'outbound',
            name: 'test outbound connection',
            connector: {
              uuid: connector.uuid,
            },
          }.to_yaml
        )
        expect(invalid_connection).not_to be_valid
        expect(invalid_connection.errors[:config_mapping]).to include("invalid: Field 'bar' is required.")
      end

      it 'should not accept call to provision when config is invalid' do
        invalid_connection = IPaaS::Connector::Connection.parse(
          {
            direction: 'outbound',
            name: 'test outbound connection',
            connector: {
              uuid: connector.uuid,
            },
          }.to_yaml
        )
        expect do
          invalid_connection.provision
        end.to raise_error('Cannot provision connection when the config is invalid.')
        expect(invalid_connection.errors[:config_mapping]).to include("invalid: Field 'bar' is required.")
      end

      def config_mapping_connection(proc_body)
        IPaaS::Connector::Connection.parse(
          {
            direction: 'outbound',
            name: 'test outbound connection',
            connector: { uuid: connector.uuid },
            config_mapping: [{ field_id: 'bar', proc: proc_body }],
          }.to_yaml
        )
      end

      it 'does not recurse when a config mapping references config' do
        self_referential = config_mapping_connection('config[:bar]')
        expect { self_referential.valid? }.not_to raise_error
        expect(self_referential.valid?).to be(true)
        expect(self_referential.config[:bar]).to be_nil
      end

      it 'does not recurse when a config mapping forces re-resolution of itself' do
        self_referential = config_mapping_connection('config(resolve: true)[:bar]')
        expect { self_referential.valid? }.not_to raise_error
        expect(self_referential.config[:bar]).to be_nil
      end
    end

    context 'runbook variables' do
      let(:runbook_variable_connection) do
        IPaaS::Connector::Connection.parse(
          {
            direction: 'outbound',
            name: 'test outbound connection',
            connector: {
              uuid: connector.uuid,
            },
            config_mapping: [
              { field_id: 'bar', runbook_variable: 'my-variable' },
            ],
          }.to_yaml
        )
      end

      it 'should not validate required fields when they are based on a runbook variable' do
        expect(runbook_variable_connection).to be_valid
      end

      it 'should resolve runbook variables when runbook is present' do
        runbook = double
        expect(runbook).to receive(:read_variable).with('my-variable') { 'myvalue' }
        runbook_variable_connection.runbook = runbook
        runbook_variable_connection.config.resolve # NOTE: that `action.run` refreshes the outbound connection config
        expect(runbook_variable_connection.config[:bar]).to eq('myvalue')
      end
    end

    describe '#update_runbook_variable' do
      it 'updates runbook variables in config_mapping' do
        connection = IPaaS::Connector::Connection.parse(
          {
            direction: 'outbound',
            name: 'test outbound connection',
            connector: {
              uuid: connector.uuid,
            },
            config_mapping: [
              { field_id: 'bar', runbook_variable: 'old-id' },
              { field_id: 'baz', proc: 'runbook.read_variable("old-id")' },
              {
                field_id: 'qux',
                nested: [
                  { field_id: 'qux1', runbook_variable: 'old-id' },
                ],
              },
            ],
          }.to_yaml
        )

        updated = connection.update_runbook_variable('old-id', 'new-id')

        expect(updated).to be_truthy
        expect(connection.config_mapping[0].runbook_variable).to eq('new-id')
        expect(connection.config_mapping[1].proc).to eq('runbook.read_variable("new-id")')
        expect(connection.config_mapping[2].nested[0].runbook_variable).to eq('new-id')
      end

      it 'returns false when nothing is updated' do
        connection = IPaaS::Connector::Connection.parse(
          {
            direction: 'outbound',
            name: 'test outbound connection',
            connector: {
              uuid: connector.uuid,
            },
            config_mapping: [
              { field_id: 'bar', fixed: 'other-value' },
            ],
          }.to_yaml
        )

        expect(connection.update_runbook_variable('old-id', 'new-id')).to be_falsey
      end
    end

    describe '#uses_runbook_variables?' do
      it 'is true when a mapping references a runbook variable' do
        runbook_variable_connection = IPaaS::Connector::Connection.parse(
          {
            direction: 'outbound',
            name: 'test outbound connection',
            connector: { uuid: connector.uuid },
            config_mapping: [
              { field_id: 'bar', runbook_variable: 'my-variable' },
            ],
          }.to_yaml
        )
        expect(runbook_variable_connection.uses_runbook_variables?).to be true
      end

      it 'is false when no mapping references a runbook variable' do
        # Contrast: the shared connection maps fields via fixed values and procs only.
        expect(connection.uses_runbook_variables?).to be false
      end
    end

    context 'uuid' do
      it 'should take the given UUID' do
        expect(connection.uuid).to eq('connection_uuid')
      end

      it 'should generate a UUID when none is provided' do
        allow(SecureRandom).to receive(:uuid_v7) { 'foo-uuid' }
        uuid_connection = IPaaS::Connector::Connection.parse({ direction: 'outbound', name: 'foo' })
        expect(uuid_connection.uuid).to eq('foo-uuid')
      end
    end

    context 'authenticate' do
      it 'should update the header when authenticate request is called' do
        request = double(headers: {})
        connection.authenticate_request(request)
        expect(request.headers[:secret_key]).to eq('dangerously shared key')
      end
    end

    context 'setup_info' do
      let(:setup_info_connector) do
        IPaaS::Connector::Connector.new('setup-info-connector') do
          outbound_connection do
            config_schema do
              field :credentials, 'Credentials', :nested do
                field :account_id, 'Account', :string
              end
            end
            setup_info do
              { 'Quick setup': { Account: { value: config[:credentials][:account_id] } } }
            end
          end
        end
      end

      it 'gives no setup info when the code reads a field from a hashed credential' do
        connection = IPaaS::Connector::Connection.parse(
          {
            uuid: 'setup_info_connection_uuid',
            direction: 'outbound',
            name: 'setup info connection',
            connector: { uuid: setup_info_connector.uuid },
            config_mapping: [{ field_id: 'credentials', variable: 'credentials_variable' }],
          },
          resolve: false,
        )
        credential = IPaaS::Encryption::HashedCredential.derive('a plaintext of at least 22 characters')
        connection.solution = double(environment: { credentials_variable: credential })

        expect(connection.setup_info).to be_nil
      end
    end

    context 'provision' do
      it 'should log some data' do
        logs = []
        allow(connection).to receive(:log) { |msg| logs << msg }
        connection.provision
        expect(logs.first).to eq('Bar set to high')
      end
    end

    context 'deprovision' do
      it 'should log some data' do
        logs = []
        allow(connection).to receive(:log) { |msg| logs << msg }
        connection.deprovision
        expect(logs.first).to eq("Bar removed for #{connection.object_id}")
      end
    end

    # The block dispatches on the resolved config value so a single connector
    # covers all result shapes.
    let(:tester_connector) do
      IPaaS::Connector::Connector.new('config-tester-connector-id') do
        outbound_connection do
          config_schema do
            field :bar, 'Bar', :string, required: true
          end
          config_tester do
            log('config_tester invoked')
            case config[:bar]
            when 'success' then { status: :success, message: 'ok' }
            when 'failed' then { status: :failed, message: 'wrong credentials' }
            when 'error' then { status: :error, message: 'cannot reach' }
            when 'string-status' then { status: 'failed', message: 'wrong credentials' }
            when 'string-keys' then { 'status' => 'success', 'message' => 'ok' }
            when 'invalid-status' then { status: :weird, message: 'x' }
            when 'not-a-hash' then 'nope'
            when 'ipaas-error' then raise IPaaS::Error, 'boom'
            else raise 'kaboom'
            end
          end
        end
      end
    end

    def tester_connection(bar_value)
      IPaaS::Connector::Connection.parse(
        {
          direction: 'outbound',
          name: 'config tester connection',
          connector: { uuid: tester_connector.uuid },
          config_mapping: [{ field_id: 'bar', fixed: bar_value }],
        },
      )
    end

    describe '#config_tester' do
      it 'returns the success result unchanged' do
        expect(tester_connection('success').config_tester).to eq({ status: :success, message: 'ok' })
      end

      it 'returns the failed result unchanged' do
        expect(tester_connection('failed').config_tester).to eq({ status: :failed, message: 'wrong credentials' })
      end

      it 'returns the error result unchanged' do
        expect(tester_connection('error').config_tester).to eq({ status: :error, message: 'cannot reach' })
      end

      it 'coerces a string status to a symbol' do
        # Contrast with 'returns the failed result unchanged' which uses a symbol status.
        expect(tester_connection('string-status').config_tester)
          .to eq({ status: :failed, message: 'wrong credentials' })
      end

      it 'accepts a result hash with string keys' do
        # Connectors may build the result from parsed JSON, which has string keys.
        expect(tester_connection('string-keys').config_tester)
          .to eq({ status: :success, message: 'ok' })
      end

      it 'normalizes an unknown status to an error result' do
        expect(tester_connection('invalid-status').config_tester)
          .to eq({ status: :error, message: 'Test returned an invalid result.' })
      end

      it 'normalizes a non-hash return value to an error result' do
        expect(tester_connection('not-a-hash').config_tester)
          .to eq({ status: :error, message: 'Test returned an invalid result.' })
      end

      it 'converts an IPaaS::Error raised by the function into an error result' do
        expect(tester_connection('ipaas-error').config_tester).to eq({ status: :error, message: 'boom' })
      end

      it 'converts a StandardError raised by the function into an error result' do
        expect(tester_connection('anything-else').config_tester).to eq({ status: :error, message: 'kaboom' })
      end

      # Transport errors come out of the HTTP client, not out of authored code, which may not name
      # those classes; so they are raised from the function-call seam the client sits behind.
      def failing_tester(error)
        connection = tester_connection('success')
        allow(connection.connection_definition)
          .to receive(:call_function).with(:config_tester, connection).and_raise(error)
        connection
      end

      def wrapped_in_connection_failed(inner)
        begin
          raise inner
        rescue inner.class => e
          raise Faraday::ConnectionFailed, e
        end
      rescue Faraday::ConnectionFailed => e
        e
      end

      it 'converts a read timeout into a timed-out error result' do
        expect(failing_tester(Faraday::TimeoutError.new('execution expired')).config_tester)
          .to eq({ status: :error, message: 'The connection test timed out.' })
      end

      it 'converts an open timeout wrapped in a connection failure into a timed-out error result' do
        # faraday-net_http delivers Net::OpenTimeout as Faraday::ConnectionFailed.
        error = wrapped_in_connection_failed(Net::OpenTimeout.new('execution expired'))

        expect(failing_tester(error).config_tester).to eq({ status: :error, message: 'The connection test timed out.' })
      end

      it 'keeps the message of a connection failure that is not a timeout' do
        # Contrast with the open-timeout case: Faraday::ConnectionFailed also
        # covers DNS and refused connections, which must not read as timeouts.
        error = wrapped_in_connection_failed(SocketError.new('getaddrinfo: name unknown'))

        expect(failing_tester(error).config_tester).to eq({ status: :error, message: 'getaddrinfo: name unknown' })
      end

      it 'returns an error result without invoking the function when the config is invalid' do
        invalid_connection = IPaaS::Connector::Connection.parse(
          {
            direction: 'outbound',
            name: 'config tester connection',
            connector: { uuid: tester_connector.uuid },
          },
        )
        logs = []
        allow(invalid_connection).to receive(:log) { |msg| logs << msg }
        expect(invalid_connection.config_tester)
          .to eq({ status: :error, message: 'Connection configuration is invalid.' })
        # The config_tester block logs on entry; no log proves it did not run.
        expect(logs).to be_empty
      end

      it 'returns an error result when the connector does not provide a config tester' do
        expect(connection.config_tester)
          .to eq({ status: :error, message: 'Connector does not provide a config tester.' })
      end

      it 'returns an error result for an inbound connection' do
        inbound_connection = IPaaS::Connector::Connection.parse(
          {
            direction: 'inbound',
            name: 'test inbound connection',
            connector: { uuid: connector.uuid },
            config_mapping: [{ field_id: :foo, fixed: 'barbie' }],
          },
        )
        expect(inbound_connection.config_tester)
          .to eq({ status: :error, message: 'Connector does not provide a config tester.' })
      end
    end

    describe '#config_tester?' do
      it 'is true when the connector defines a config_tester on an outbound connection' do
        expect(tester_connection('success').config_tester?).to be true
      end

      it 'is false when the connector does not define a config_tester' do
        # Contrast with 'is true when the connector defines a config_tester'.
        expect(connection.config_tester?).to be false
      end

      it 'is false for an inbound connection' do
        inbound_connection = IPaaS::Connector::Connection.parse(
          {
            direction: 'inbound',
            name: 'test inbound connection',
            connector: { uuid: connector.uuid },
            config_mapping: [{ field_id: :foo, fixed: 'barbie' }],
          },
        )
        expect(inbound_connection.config_tester?).to be false
      end
    end

    it 'should define a self reference' do
      expect(connection.outbound_connection).to eq(connection)
      expect(connection.inbound_connection).to be_nil
    end
  end

  context 'a Lookup Tables connection' do
    around { |example| IPaaS::Connector::Connector.uuid_scope({}) { example.run } }

    before do
      [IPaaS::Job::LookupTables::CONNECTOR_UUID, 'another-connector-id'].each do |uuid|
        IPaaS::Connector::Connector.new(uuid) do
          outbound_connection do
            config_schema do
              field :table, 'Table', :string
              field :columns, 'Columns', :hash
              field :note, 'Note', :string
            end
          end
        end
      end
    end

    def table_connection(*config_mapping, connector: IPaaS::Job::LookupTables::CONNECTOR_UUID)
      IPaaS::Connector::Connection.parse(
        { direction: 'outbound', name: 'Device map', connector: { uuid: connector }, config_mapping: config_mapping },
      )
    end

    it 'accepts a fixed table and columns, and any mapping of another field' do
      connection = table_connection({ field_id: 'table', fixed: 'Codes' },
                                    { field_id: 'columns', fixed: { table_uuid: 'x' } },
                                    { field_id: 'note', proc: '"a" + "b"' })

      expect(connection).to be_valid
      expect(connection.config).to eq('table' => 'Codes', 'columns' => { 'table_uuid' => 'x' }, 'note' => 'ab')
    end

    [
      { proc: '"Codes"' },
      { variable: 'TABLE' },
      { runbook_variable: 'table-variable' },
      { nested: [{ field_id: 'table_uuid', fixed: 'x' }] },
    ].each do |mapping|
      it "refuses a #{mapping.keys.first} mapping of the table or the columns field with one message" do
        fixed = { 'table' => 'Codes', 'columns' => { table_uuid: 'x' } }
        connections = fixed.keys.map do |field_id|
          others = fixed.except(field_id).map { |id, value| { field_id: id, fixed: value } }
          table_connection({ field_id: field_id, **mapping }, *others)
        end

        expect(connections.map(&:valid?)).to eq([false, false])
        expect(connections.map { |connection| connection.errors.full_messages })
          .to eq([[IPaaS::Job::LookupTables::FIXED_TABLE]] * 2)
      end
    end

    it 'refuses a table proc with the one message, also when the proc is itself invalid' do
      connection = table_connection({ field_id: 'table', proc: 'eval("1")' }, { field_id: 'columns', fixed: {} })

      expect(connection).not_to be_valid
      expect(connection.errors.full_messages).to eq([IPaaS::Job::LookupTables::FIXED_TABLE])
    end

    it 'leaves the same fields of another connector to their usual rules' do
      connection = table_connection({ field_id: 'table', proc: '"Codes"' }, connector: 'another-connector-id')

      expect(connection).to be_valid
      expect(connection.config).to include('table' => 'Codes')
    end
  end

  context 'connection template helpers' do
    let(:helpers_connector) do
      IPaaS::Connector::Connector.new('connection-helpers-connector-id') do
        helper :shared_suffix do
          'connector'
        end
        inbound_connection do
          config_schema do
            field :foo, 'Foo', :string
          end
          helper :inbound_greeting do
            "inbound #{helpers.shared_suffix}"
          end
          validate do |_request|
            discard_trigger_event!(helpers.inbound_greeting)
          end
        end
        outbound_connection do
          config_schema do
            field :bar, 'Bar', :string, required: true
          end
          helper :local_message do
            "local #{helpers.shared_suffix}"
          end
          config_tester do
            { status: :success, message: helpers.local_message }
          end
        end
      end
    end

    def parse_connection(direction, config_mapping)
      IPaaS::Connector::Connection.parse(
        {
          direction: direction,
          name: "test #{direction} connection",
          connector: { uuid: helpers_connector.uuid },
          config_mapping: config_mapping,
        },
      )
    end

    it 'resolves outbound connection helpers and falls back to connector helpers' do
      connection = parse_connection('outbound', [{ field_id: 'bar', fixed: 'high' }])
      # 'local connector' proves both the connection-local helper and its
      # parent fallback to the connector-level helper resolved.
      expect(connection.config_tester).to eq({ status: :success, message: 'local connector' })
    end

    it 'resolves inbound connection helpers and falls back to connector helpers' do
      connection = parse_connection('inbound', [{ field_id: 'foo', fixed: 'barbie' }])
      # 'inbound connector' proves both the connection-local helper (inbound_greeting)
      # and its parent fallback to the connector-level helper (shared_suffix) resolved.
      expect { connection.validate_request(double) }
        .to raise_error(IPaaS::Job::DiscardTriggerEvent, 'inbound connector')
    end

    it 'reaches a connector-level helper through the connection helpers' do
      connection = parse_connection('outbound', [{ field_id: 'bar', fixed: 'high' }])
      # shared_suffix is defined only on the connector, proving the parent chain
      # is walked for a helper missing on the connection template.
      expect(connection.helpers.shared_suffix).to eq('connector')
    end

    it 'raises NoMethodError for a helper not defined anywhere in the chain' do
      connection = parse_connection('outbound', [{ field_id: 'bar', fixed: 'high' }])
      # Contrast with 'reaches a connector-level helper through the connection helpers'.
      expect { connection.helpers.unknown_helper }
        .to raise_error(NoMethodError, "Missing helper method 'unknown_helper'.")
    end

    # A connection with no connector still answers with a proxy rather than nil.
    it 'refuses every name when the connection has no connector' do
      connection = IPaaS::Connector::Connection.new('no-connector-uuid')

      expect { connection.helpers.send(:eval, '1 + 1') }
        .to raise_error(NoMethodError, "Missing helper method 'send'.")
    end
  end

  # copy_connection_values seeds a Connection's name, direction and description from
  # the incoming hash, which the designer populates from the chosen connector. So a
  # Connection inherits connector-derived values, and any attribute it shares with
  # Connector must validate identically — a stricter Connection rule silently rejects
  # a value the connector allows. This guards the regression where the connector name
  # allowed 3 characters but the connection required 4, so an auto-named "CSV"
  # connection was rejected. See request #77484427.
  describe 'validation parity with Connector for copied attributes' do
    copied_attributes = [:name, :direction, :description] # mirrors copy_connection_values
    shared_attributes = copied_attributes & IPaaS::Connector::Connector.attribute_names

    it 'shares name and description with Connector (direction is connection-only)' do
      expect(shared_attributes).to contain_exactly(:name, :description)
    end

    shared_attributes.each do |attribute|
      it "validates #{attribute} identically to Connector" do
        expect(validator_signatures(IPaaS::Connector::Connection, attribute))
          .to eq(validator_signatures(IPaaS::Connector::Connector, attribute))
      end
    end

    def validator_signatures(klass, attribute)
      klass.validators_on(attribute)
           .map { |validator| [validator.kind, validator.options] }
           .sort_by { |kind, _options| kind.to_s }
    end
  end

  describe 'schema blocks copied from the connection template' do
    it 'keep the template connector as their owner when the connection connector is reassigned' do
      owner = IPaaS::Connector::Connector.new('schema-owner') do
        name 'Schema owner'
        inbound_connection do
          api_key_validator
          config_schema { field :foo, 'Foo', :string }
        end
      end
      other = IPaaS::Connector::Connector.new('other-owner') { name 'Other' }
      connection = IPaaS::Connector::Connection.new('copied').tap do |c|
        c.direction :inbound
        c.connector owner
        c.copy_schema_blocks_from(owner.inbound_connection, :config_schema)
      end

      connection.connector(other)

      expect(connection.connector).to be(other)
      expect(connection.config_schema.connector).to be(owner)
    end
  end

  describe 'grouping by configuration' do
    def parsed(direction, connector_uuid)
      IPaaS::Connector::Connection.parse({ uuid: "#{direction}_#{connector_uuid}", direction: direction,
                                           name: 'grouped', connector: { uuid: connector_uuid }, })
    end

    def grouped
      bare = IPaaS::Connector::Connector.new('bare-connector-id') { name 'Bare' }
      [parsed(:inbound, connector.uuid), parsed(:outbound, connector.uuid), parsed(:outbound, bare.uuid)]
    end

    describe '#configurable?' do
      it 'is true for a connection whose connector gives it config fields, and false for one with none' do
        expect(grouped.map(&:configurable?)).to eq([true, true, false])
      end
    end

    describe '#inbound_outbound_internal' do
      it 'groups an inbound connection as inbound, a configurable outbound one as outbound and the other as ' \
         'internal' do
        expect(grouped.map(&:inbound_outbound_internal)).to eq([:inbound, :outbound, :internal])
      end
    end
  end

  describe 'a connector that is not available' do
    def parse_with(connector_hash)
      IPaaS::Connector::Connection.parse(
        { uuid: 'orphan_uuid', direction: :outbound, name: 'orphan connection', connector: connector_hash }.compact
      )
    end

    it 'names the referenced connector uuid in its error' do
      connection = parse_with({ uuid: 'unavailable-connector-id' })

      expect(connection).not_to be_valid
      expect(connection.errors[:connector]).to eq(["'unavailable-connector-id' is not available."])
      expect(connection.missing_connector_uuid).to eq('unavailable-connector-id')
    end

    it 'reports a blank connector when the file references none' do
      connection = parse_with(nil)

      expect(connection).not_to be_valid
      expect(connection.errors[:connector]).to eq(["can't be blank"])
      expect(connection.missing_connector_uuid).to be_nil
    end

    it 'has no missing connector uuid when the connector is available' do
      connection = parse_with({ uuid: connector.uuid })
      connection.validate

      expect(connection.errors[:connector]).to be_empty
      expect(connection.missing_connector_uuid).to be_nil
    end

    it 'keeps the referenced connector uuid when serialized' do
      expect(parse_with({ uuid: 'unavailable-connector-id' }).to_h[:connector])
        .to eq({ uuid: 'unavailable-connector-id' })
    end

    it 'serializes no connector when the file references none' do
      expect(parse_with(nil).to_h).not_to have_key(:connector)
    end
  end
end
