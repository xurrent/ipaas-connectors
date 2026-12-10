require 'spec_helper'

describe 'Microsoft Exchange Online Add email alias Action', :action, :microsoft_exchange_online do
  let(:action_template_id) { '01a1f2c3-0299-7db0-9ea4-2dc1de74b7ef' }

  def input(overrides = {})
    { mailbox: 'jane@contoso.com', alias: 'jane.smith@contoso.com' }.merge(overrides)
  end

  let(:mailbox) do
    { EmailAddresses: ['SMTP:jane@contoso.com', 'smtp:jane@contoso.onmicrosoft.com', 'X500:/o=x'], IsDirSynced: false }
  end

  def stub_address_free
    stub_cmdlet_error('Get-Recipient', status: 404, code: 'NotFound', exception: 'ManagementObjectNotFoundException',
                                       with: { Identity: 'jane.smith@contoso.com' })
  end

  before { stub_cmdlet('Get-AcceptedDomain', output: [{ DomainName: 'contoso.com' }], with: {}) }

  it 'adds the alias as a secondary address and reports the change' do
    stub_mailbox(mailbox, identity: 'jane@contoso.com')
    stub_address_free
    stub_cmdlet('Set-Mailbox', output: [])
    output = run_action(input)
    expected = { Identity: 'jane@contoso.com', EmailAddresses: { add: ['smtp:jane.smith@contoso.com'] } }
    expect(cmdlet_request('Set-Mailbox', expected)).to have_been_made
    expect(output).to eq('mailbox' => 'jane@contoso.com', 'alias' => 'jane.smith@contoso.com', 'changed' => true)
  end

  it 'changes nothing when the mailbox already carries the alias, in any case' do
    stub_cmdlet('Get-Mailbox',
                output: [mailbox.merge(EmailAddresses: ['SMTP:jane@contoso.com', 'smtp:Jane.Smith@Contoso.com'])],
                with: { Identity: 'jane@contoso.com' })
    expect(run_action(input)['changed']).to be(false)
    expect(cmdlet_request('Set-Mailbox')).not_to have_been_made
  end

  it 'refuses an alias another recipient already uses' do
    stub_mailbox(mailbox, identity: 'jane@contoso.com')
    stub_cmdlet('Get-Recipient', output: [{ Name: 'Jane Smith', RecipientTypeDetails: 'UserMailbox' }],
                                 with: { Identity: 'jane.smith@contoso.com' })
    expect { run_action(input) }
      .to raise_error(IPaaS::Job::FailJob,
                      "Address 'jane.smith@contoso.com' already belongs to UserMailbox 'Jane Smith'.")
  end

  it 'refuses an alias outside the accepted domains' do
    stub_mailbox(mailbox, identity: 'jane@contoso.com')
    expect do
      run_action(input(alias: 'jane@gmail.com'))
    end.to raise_error(IPaaS::Job::FailJob, /outside the organization/)
  end

  it 'matches an alias given in other letter case' do
    stub_mailbox(mailbox.merge(EmailAddresses: ['smtp:jane.smith@contoso.com']), identity: 'jane@contoso.com')
    expect(run_action(input(alias: 'Jane.Smith@Contoso.COM'))['changed']).to be(false)
  end

  it 'reports no change for a synchronized mailbox that already carries the alias' do
    stub_mailbox(mailbox.merge(IsDirSynced: 'True', EmailAddresses: ['smtp:jane.smith@contoso.com']),
                 identity: 'jane@contoso.com')
    expect(run_action(input)['changed']).to be(false)
  end

  it 'adds the alias to a synchronized mailbox whose Exchange attributes are managed in the cloud' do
    stub_mailbox(mailbox.merge(IsDirSynced: 'True', IsExchangeCloudManaged: 'True'), identity: 'jane@contoso.com')
    stub_address_free
    stub_cmdlet('Set-Mailbox', output: [])
    expect(run_action(input)['changed']).to be(true)
  end

  it 'refuses a mailbox synchronized from on-premises and names proxyAddresses' do
    stub_mailbox(mailbox.merge(IsDirSynced: 'True'), identity: 'jane@contoso.com')
    expect { run_action(input) }.to raise_error(IPaaS::Job::FailJob, /Set proxyAddresses on the on-premises account/)
  end
end
