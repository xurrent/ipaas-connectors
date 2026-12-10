require 'spec_helper'

RSpec.describe IPaaS::TestCase::Trigger do
  describe '#parse' do
    it 'parses a trigger with mocked outputs' do
      trigger = {
        mocked_output: [
          { field_id: :method, fixed: 'GET' },
          {
            field_id: :query_parameters,
            nested: [
              { field_id: :name, proc: '"connect" + "ion"' },
              { field_id: :value, fixed: 'keep-alive' },
            ],
          },
        ],
      }
      parsed = IPaaS::TestCase::Trigger.parse(trigger)
      expect(parsed).to be_a(IPaaS::TestCase::Trigger)
      expect(parsed.to_h_ref).to eq(trigger)
    end

    it 'fails with invalid input' do
      trigger = [{ mocked_output: [] }]
      expect do
        IPaaS::TestCase::Trigger.parse(trigger)
      end.to raise_error(IPaaS::Error, 'Trigger must be a hash.')
    end

    it 'fails with a clear message when mocked_output is not a list' do
      trigger = { mocked_output: { field_id: :method, fixed: 'GET' } }
      expect do
        IPaaS::TestCase::Trigger.parse(trigger)
      end.to raise_error(IPaaS::Error, "mocked_output must be a list. Start each field with '- field_id:'.")
    end

    it 'parses a trigger with mocked job context identifier' do
      trigger = {
        mocked_output: [
          { field_id: :method, fixed: 'GET' },
        ],
        mocked_job_context_identifier: 1,
      }
      parsed = IPaaS::TestCase::Trigger.parse(trigger)
      expect(parsed).to be_a(IPaaS::TestCase::Trigger)
      expect(parsed.to_h_ref[:mocked_job_context_identifier]).to eq('1')
    end
  end

  describe 'validations' do
    it 'accepts a mocked_job_context_identifier at the limit and refuses one character more' do
      limit = IPaaS::Job::Context::MAX_JOB_CONTEXT_IDENTIFIER_LENGTH
      parse = ->(identifier) {
        IPaaS::TestCase::Trigger.parse(mocked_output: [{ field_id: :method, fixed: 'GET' }],
                                       mocked_job_context_identifier: identifier)
      }

      expect(parse.call('a' * limit)).to be_valid
      too_long = parse.call('a' * (limit + 1))
      expect(too_long).not_to be_valid
      expect(too_long.errors[:mocked_job_context_identifier])
        .to eq(["is too long (maximum is #{limit} characters)"])
    end
  end
end
