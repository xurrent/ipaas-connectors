require 'spec_helper'

describe 'Microsoft Exchange Online Convert mailbox to shared Action', :action, :microsoft_exchange_online do
  let(:action_template_id) { '01a1f2c3-028c-7e7f-bcbe-18649dceec02' }

  def input(overrides = {})
    { mailbox: 'leaver@contoso.com' }.merge(overrides)
  end

  let(:user_mailbox) do
    { RecipientTypeDetails: 'UserMailbox', LitigationHoldEnabled: false, InPlaceHolds: [], ArchiveStatus: 'None',
      ComplianceTagHoldApplied: false, DelayHoldApplied: false, DelayReleaseHoldApplied: false, }
  end

  def stub_size(text)
    stub_cmdlet('Get-MailboxStatistics', output: [{ TotalItemSize: text }], with: { Identity: 'leaver@contoso.com' })
  end

  let(:shared_mailbox) { user_mailbox.merge(RecipientTypeDetails: 'SharedMailbox') }

  def stub_reads(*answers)
    stub_cmdlet_answers('Get-Mailbox', answers.zip, with: { Identity: 'leaver@contoso.com' })
  end

  it 'converts a user mailbox under 50 GB, waits until Exchange reads it as shared and reports its size' do
    stub_reads(user_mailbox, user_mailbox, user_mailbox, shared_mailbox)
    stub_size('1.2 GB (1,288,490,188 bytes)')
    stub_cmdlet('Set-Mailbox', output: [])
    output = run_action(input)
    expect(cmdlet_request('Set-Mailbox', { Identity: 'leaver@contoso.com', Type: 'Shared' })).to have_been_made
    expect(cmdlet_request('Get-Mailbox')).to have_been_made.times(4)
    expect(output).to eq('mailbox' => 'leaver@contoso.com', 'previous_type' => 'UserMailbox',
                         'total_item_size_bytes' => 1_288_490_188, 'changed' => true)
  end

  it 'stops waiting for the new type after 30 seconds' do
    Timecop.freeze do
      reads = 0
      stub_request(:post, invoke_url)
        .with { |request| matches_cmdlet?(request, 'Get-Mailbox', { Identity: 'leaver@contoso.com' }) }
        .to_return do
          reads += 1
          Timecop.freeze(30.seconds.from_now) if reads == 2
          { status: 200, body: { value: [user_mailbox] }.to_json, headers: { 'Content-Type' => 'application/json' } }
        end
      stub_size('1.2 GB (1,288,490,188 bytes)')
      stub_cmdlet('Set-Mailbox', output: [])
      expect(run_action(input)['changed']).to be(true)
      expect(reads).to eq(2)
    end
  end

  it 'stops waiting for the new type after 300 reads' do
    Timecop.freeze do
      stub_mailbox(user_mailbox)
      stub_size('1.2 GB (1,288,490,188 bytes)')
      stub_cmdlet('Set-Mailbox', output: [])
      expect(run_action(input)['changed']).to be(true)
      expect(cmdlet_request('Get-Mailbox')).to have_been_made.times(301)
    end
  end

  [[429, 'paused'], [500, 'failed']].each do |status, outcome|
    it "reports the conversion when a read while waiting is #{outcome}, as the change was made" do
      stub_request(:post, invoke_url)
        .with { |request| matches_cmdlet?(request, 'Get-Mailbox', { Identity: 'leaver@contoso.com' }) }
        .to_return({ status: 200, body: { value: [user_mailbox] }.to_json,
                     headers: { 'Content-Type' => 'application/json' }, },
                   { status: status, body: '', headers: { 'Retry-After' => '5' } })
      stub_size('1.2 GB (1,288,490,188 bytes)')
      stub_cmdlet('Set-Mailbox', output: [])
      expect(run_action(input)).to include('previous_type' => 'UserMailbox', 'changed' => true)
      expect(cmdlet_request('Get-Mailbox')).to have_been_made.twice
    end
  end

  it 'reports the conversion when a read while waiting raises any other error' do
    refused = Faraday::SSLError.new('SSL_connect returned=1 errno=0 state=error: certificate verify failed')
    stub_request(:post, invoke_url)
      .with { |request| matches_cmdlet?(request, 'Get-Mailbox', { Identity: 'leaver@contoso.com' }) }
      .to_return({ status: 200, body: { value: [user_mailbox] }.to_json,
                   headers: { 'Content-Type' => 'application/json' }, }).then.to_raise(refused)
    stub_size('1.2 GB (1,288,490,188 bytes)')
    stub_cmdlet('Set-Mailbox', output: [])
    expect(run_action(input)).to include('previous_type' => 'UserMailbox', 'changed' => true)
    expect(cmdlet_request('Get-Mailbox')).to have_been_made.twice
  end

  it 'refuses a mailbox with a real hold beside an exclusion' do
    stub_mailbox(user_mailbox.merge(InPlaceHolds: ['-mbxe9b52bf7ab3b46a2', 'UniH7d8a']))
    expect { run_action(input) }.to raise_error(IPaaS::Job::FailJob, /'leaver@contoso.com' is on hold/)
  end

  it 'refuses a mailbox whose items a retention label holds' do
    stub_mailbox(user_mailbox.merge(ComplianceTagHoldApplied: true))
    expect { run_action(input) }
      .to raise_error(IPaaS::Job::FailJob, "Mailbox 'leaver@contoso.com' is on hold. A shared mailbox without a " \
                                           'licence keeps no hold, so keep it licensed.')
    expect(cmdlet_request('Set-Mailbox')).not_to have_been_made
  end

  %w[DelayHoldApplied DelayReleaseHoldApplied].each do |flag|
    it "refuses a mailbox with #{flag}, a hold Exchange keeps for 30 days after one is removed" do
      stub_mailbox(user_mailbox.merge(flag => true))
      expect { run_action(input) }
        .to raise_error(IPaaS::Job::FailJob, "Mailbox 'leaver@contoso.com' is on a delay hold, which Exchange keeps " \
                                             'for 30 days after a hold is removed, and longer while the account is ' \
                                             'disabled. Keep it licensed until the delay hold ends.')
      expect(cmdlet_request('Set-Mailbox')).not_to have_been_made
    end
  end

  it 'converts a mailbox whose only retention policies delete items or publish labels, as they hold nothing' do
    stub_reads(user_mailbox.merge(InPlaceHolds: %w[mbxcdbbb86ce60342489bff371876e7f224:1 skp127d7cf1076947929bf1:1]),
               shared_mailbox)
    stub_size('1.2 GB (1,288,490,188 bytes)')
    stub_cmdlet('Set-Mailbox', output: [])
    expect(run_action(input)['changed']).to be(true)
  end

  %w[mbx7cfb30345d454ac0a989ab3041051209:2 grp1a0a132ee8944501a4bb6a452ec31171:3].each do |policy|
    it "refuses a mailbox under a retention policy that holds items (#{policy[-2..]})" do
      stub_mailbox(user_mailbox.merge(InPlaceHolds: ['mbxcdbbb86ce60342489bff371876e7f224:1', policy]))
      expect { run_action(input) }.to raise_error(IPaaS::Job::FailJob, /'leaver@contoso.com' is on hold/)
      expect(cmdlet_request('Set-Mailbox')).not_to have_been_made
    end
  end

  it 'refuses a mailbox synchronized from on-premises, which synchronization would turn back into a user mailbox' do
    stub_mailbox(user_mailbox.merge(IsDirSynced: true, IsExchangeCloudManaged: false))
    expect { run_action(input) }
      .to raise_error(IPaaS::Job::FailJob, "Mailbox 'leaver@contoso.com' is synchronized from on-premises Active " \
                                           'Directory, which would undo this change. Run Set-RemoteMailbox -Type ' \
                                           'Shared on the on-premises Exchange server, then convert it in Exchange ' \
                                           'Online.')
    expect(cmdlet_request('Set-Mailbox')).not_to have_been_made
  end

  it 'converts a synchronized mailbox whose Exchange attributes are managed in the cloud' do
    stub_reads(user_mailbox.merge(IsDirSynced: true, IsExchangeCloudManaged: 'True'), shared_mailbox)
    stub_size('1.2 GB (1,288,490,188 bytes)')
    stub_cmdlet('Set-Mailbox', output: [])
    expect(run_action(input)['changed']).to be(true)
    expect(cmdlet_request('Set-Mailbox', { Identity: 'leaver@contoso.com', Type: 'Shared' })).to have_been_made
  end

  it 'converts a mailbox that is only excluded from an organization-wide retention policy' do
    stub_reads(user_mailbox.merge(InPlaceHolds: ['-mbxe9b52bf7ab3b46a286308ecb29624696']), shared_mailbox)
    stub_size('1.2 GB (1,288,490,188 bytes)')
    stub_cmdlet('Set-Mailbox', output: [])
    expect(run_action(input)['changed']).to be(true)
  end

  it 'changes nothing when the mailbox already is shared' do
    stub_mailbox({ RecipientTypeDetails: 'SharedMailbox' })
    expect(run_action(input)).to eq('mailbox' => 'leaver@contoso.com', 'previous_type' => 'SharedMailbox',
                                    'changed' => false)
    expect(cmdlet_request('Set-Mailbox')).not_to have_been_made
  end

  it 'refuses a mailbox that is not a user mailbox' do
    stub_mailbox({ RecipientTypeDetails: 'RoomMailbox' })
    expect { run_action(input) }
      .to raise_error(IPaaS::Job::FailJob,
                      "Mailbox 'leaver@contoso.com' is a RoomMailbox; only a UserMailbox is converted.")
  end

  it 'refuses a mailbox whose type Exchange does not report' do
    stub_mailbox({ Name: 'Leaver' })
    expect { run_action(input) }.to raise_error(IPaaS::Job::FailJob, /is a mailbox of unknown type/)
  end

  it 'refuses a mailbox on litigation hold' do
    stub_mailbox(user_mailbox.merge(LitigationHoldEnabled: true))
    expect { run_action(input) }.to raise_error(IPaaS::Job::FailJob, /'leaver@contoso.com' is on hold/)
  end

  it 'refuses a mailbox on in-place hold' do
    stub_mailbox(user_mailbox.merge(InPlaceHolds: ['UniH7d8a']))
    expect { run_action(input) }.to raise_error(IPaaS::Job::FailJob, /'leaver@contoso.com' is on hold/)
  end

  it 'refuses a mailbox with an active archive' do
    stub_mailbox(user_mailbox.merge(ArchiveStatus: 'Active'))
    expect { run_action(input) }.to raise_error(IPaaS::Job::FailJob, /has an active archive/)
  end

  it 'refuses a mailbox over 50 GB' do
    stub_mailbox(user_mailbox)
    stub_size('51 GB (54,760,833,024 bytes)')
    expect { run_action(input) }
      .to raise_error(IPaaS::Job::FailJob,
                      "Mailbox 'leaver@contoso.com' holds 54760833024 bytes, more than the 50 GB an unlicensed " \
                      'shared mailbox may hold. Keep it licensed.')
    expect(cmdlet_request('Set-Mailbox')).not_to have_been_made
  end

  it 'converts a mailbox of exactly 50 GB' do
    stub_reads(user_mailbox, shared_mailbox)
    stub_size('50 GB (53,687,091,200 bytes)')
    stub_cmdlet('Set-Mailbox', output: [])
    expect(run_action(input)['changed']).to be(true)
  end

  it 'refuses to convert when the size cannot be read, since the limit cannot be checked' do
    stub_mailbox(user_mailbox)
    stub_size('Unlimited')
    expect { run_action(input) }.to raise_error(IPaaS::Job::FailJob, /could not be read from 'Unlimited'/)
  end

  it 'fails when Exchange returns no statistics' do
    stub_mailbox(user_mailbox)
    stub_cmdlet('Get-MailboxStatistics', output: [], with: { Identity: 'leaver@contoso.com' })
    expect { run_action(input) }
      .to raise_error(IPaaS::Job::FailJob,
                      "Statistics of mailbox 'leaver@contoso.com' was not found in Exchange Online.")
  end
end
