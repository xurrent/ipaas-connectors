require 'spec_helper'

describe 'Microsoft Exchange Online Create shared mailbox Action', :action, :microsoft_exchange_online do
  let(:action_template_id) { '01a1f2c3-028a-71f2-95e8-12d120e87bed' }

  def input(overrides = {})
    { name: 'Support', display_name: nil, address: 'support@contoso.com', alias: nil,
      owners: ['jane@contoso.com'], }.merge(overrides)
  end

  def stub_address_free
    stub_cmdlet_error('Get-Recipient', status: 404, code: 'NotFound', exception: 'ManagementObjectNotFoundException',
                                       with: { Identity: 'support@contoso.com' })
  end

  def stub_owners(*owners)
    owners.each { |owner| stub_recipient(owner, 'UserMailbox') }
  end

  def grant_for(owner)
    { Identity: 'support@contoso.com', User: owner, AccessRights: ['FullAccess'], InheritanceType: 'All',
      AutoMapping: true, }
  end

  describe 'when the address is free' do
    before do
      stub_address_free
      stub_owners('jane@contoso.com', 'blake@contoso.com')
      stub_cmdlet('New-Mailbox', output: [{ Name: 'Support' }])
      stub_cmdlet('Get-MailboxPermission', output: [],
                                           with: { Identity: 'support@contoso.com', User: 'jane@contoso.com' })
      stub_cmdlet('Add-MailboxPermission', output: [])
    end

    it 'creates the shared mailbox, grants each owner Full Access and reports both' do
      stub_cmdlet('Get-MailboxPermission', output: [],
                                           with: { Identity: 'support@contoso.com', User: 'blake@contoso.com' })
      output = run_action(input(owners: ['jane@contoso.com', 'blake@contoso.com']))
      expect(cmdlet_request('New-Mailbox', { Shared: true, Name: 'Support', DisplayName: 'Support',
                                             PrimarySmtpAddress: 'support@contoso.com', })).to have_been_made
      expect(cmdlet_request('Add-MailboxPermission', grant_for('jane@contoso.com'))).to have_been_made
      expect(cmdlet_request('Add-MailboxPermission', grant_for('blake@contoso.com'))).to have_been_made
      expect(output).to eq('mailbox' => 'support@contoso.com', 'created' => true,
                           'owners_granted' => ['jane@contoso.com', 'blake@contoso.com'], 'changed' => true)
    end

    it 'grants the owners of a mailbox it just created without reading their permissions first' do
      run_action(input(owners: ['jane@contoso.com', 'blake@contoso.com']))
      expect(cmdlet_request('Get-MailboxPermission')).not_to have_been_made
      expect(cmdlet_request('Add-MailboxPermission')).to have_been_made.twice
    end

    it 'grants an owner named twice once' do
      output = run_action(input(owners: ['jane@contoso.com', 'JANE@contoso.com']))
      expect(cmdlet_request('Add-MailboxPermission')).to have_been_made.once
      expect(output['owners_granted']).to eq(['jane@contoso.com'])
    end

    it 'sends the display name and alias the step gives' do
      run_action(input(display_name: 'Customer Support', alias: 'support'))
      expect(cmdlet_request('New-Mailbox', { Shared: true, Name: 'Support', DisplayName: 'Customer Support',
                                             PrimarySmtpAddress: 'support@contoso.com', Alias: 'support', }))
        .to have_been_made
    end

    it 'creates the mailbox with no owners when the step names none' do
      output = run_action(input(owners: nil))
      expect(output['owners_granted']).to eq([])
      expect(output['changed']).to be(true)
    end

    it 'refuses an owner Exchange cannot find before it creates the mailbox' do
      stub_cmdlet_error('Get-Recipient', status: 404, exception: 'ManagementObjectNotFoundException',
                                         with: { Identity: 'ghost@contoso.com' })
      expect { run_action(input(owners: ['jane@contoso.com', 'ghost@contoso.com'])) }
        .to raise_error(IPaaS::Job::FailJob, "Owner 'ghost@contoso.com' is not a recipient in this tenant.")
      expect(cmdlet_request('New-Mailbox')).not_to have_been_made
      expect(cmdlet_request('Add-MailboxPermission')).not_to have_been_made
    end

    it 'refuses a distribution list as owner before it creates the mailbox, as Exchange cannot grant it' do
      stub_cmdlet('Get-Recipient', output: [{ Name: 'Team', RecipientType: 'MailUniversalDistributionGroup' }],
                                   with: { Identity: 'team@contoso.com' })
      expect { run_action(input(owners: ['team@contoso.com'])) }
        .to raise_error(IPaaS::Job::FailJob, "Owner 'team@contoso.com' is a MailUniversalDistributionGroup. Full " \
                                             'Access goes to a user, a mail user or a mail-enabled security group.')
      expect(cmdlet_request('New-Mailbox')).not_to have_been_made
    end

    it 'refuses an owner whose type Exchange does not report' do
      stub_cmdlet('Get-Recipient', output: [{ Name: 'Odd' }], with: { Identity: 'odd@contoso.com' })
      expect { run_action(input(owners: ['odd@contoso.com'])) }
        .to raise_error(IPaaS::Job::FailJob, /\AOwner 'odd@contoso.com' is a recipient of unknown type\./)
    end

    it 'grants a mail-enabled security group' do
      stub_cmdlet('Get-Recipient', output: [{ Name: 'Support team', RecipientType: 'MailUniversalSecurityGroup' }],
                                   with: { Identity: 'support-team@contoso.com' })
      stub_cmdlet('Get-MailboxPermission', output: [],
                                           with: { Identity: 'support@contoso.com', User: 'support-team@contoso.com' })
      expect(run_action(input(owners: ['support-team@contoso.com']))['owners_granted'])
        .to eq(['support-team@contoso.com'])
    end

    it 'grants a mail user' do
      stub_cmdlet('Get-Recipient', output: [{ Name: 'Partner', RecipientType: 'MailUser' }],
                                   with: { Identity: 'partner@fabrikam.com' })
      stub_cmdlet('Get-MailboxPermission', output: [],
                                           with: { Identity: 'support@contoso.com', User: 'partner@fabrikam.com' })
      expect(run_action(input(owners: ['partner@fabrikam.com']))['owners_granted']).to eq(['partner@fabrikam.com'])
      expect(cmdlet_request('Add-MailboxPermission', grant_for('partner@fabrikam.com'))).to have_been_made
    end

    it 'sends the name without the spaces around it' do
      run_action(input(name: '  Support  '))
      expect(cmdlet_request('New-Mailbox', { Shared: true, Name: 'Support', DisplayName: 'Support',
                                             PrimarySmtpAddress: 'support@contoso.com', })).to have_been_made
    end

    it 'sends a name that holds a slash, which is no identity' do
      run_action(input(name: 'Support / EMEA'))
      expect(cmdlet_request('New-Mailbox', { Shared: true, Name: 'Support / EMEA', DisplayName: 'Support / EMEA',
                                             PrimarySmtpAddress: 'support@contoso.com', })).to have_been_made
    end

    it 'accepts an address written with an smtp prefix' do
      expect(run_action(input(address: 'SMTP:support@contoso.com'))['mailbox']).to eq('support@contoso.com')
    end
  end

  describe 'when a shared mailbox with the address already exists' do
    before do
      stub_cmdlet('Get-Recipient', output: [{ Name: 'Support', RecipientTypeDetails: 'SharedMailbox' }],
                                   with: { Identity: 'support@contoso.com' })
      stub_owners('jane@contoso.com', 'bob@contoso.com')
    end

    it 'does not create it again and only grants the owners who lack access' do
      stub_cmdlet('Get-MailboxPermission', output: [{ AccessRights: ['FullAccess'], Deny: false, IsInherited: false }],
                                           with: { Identity: 'support@contoso.com', User: 'jane@contoso.com' })
      stub_cmdlet('Get-MailboxPermission', output: [],
                                           with: { Identity: 'support@contoso.com', User: 'bob@contoso.com' })
      stub_cmdlet('Add-MailboxPermission', output: [])
      output = run_action(input(owners: ['jane@contoso.com', 'bob@contoso.com']))
      expect(cmdlet_request('New-Mailbox')).not_to have_been_made
      expect(cmdlet_request('Add-MailboxPermission', { Identity: 'support@contoso.com', User: 'bob@contoso.com',
                                                       AccessRights: ['FullAccess'], InheritanceType: 'All',
                                                       AutoMapping: true, })).to have_been_made.once
      expect(cmdlet_request('Add-MailboxPermission', grant_for('jane@contoso.com'))).not_to have_been_made
      expect(output).to include('created' => false, 'owners_granted' => ['bob@contoso.com'], 'changed' => true)
    end

    it 'reports no change when every owner already has access' do
      stub_cmdlet('Get-MailboxPermission', output: [{ AccessRights: ['FullAccess'], Deny: false, IsInherited: false }],
                                           with: { Identity: 'support@contoso.com', User: 'jane@contoso.com' })
      expect(run_action(input)).to include('created' => false, 'owners_granted' => [], 'changed' => false)
    end
  end

  it 'refuses an address that belongs to another kind of recipient' do
    stub_cmdlet('Get-Recipient', output: [{ Name: 'Jane Doe', RecipientTypeDetails: 'UserMailbox' }],
                                 with: { Identity: 'support@contoso.com' })
    expect { run_action(input) }
      .to raise_error(IPaaS::Job::FailJob, "Address 'support@contoso.com' already belongs to UserMailbox 'Jane Doe'. " \
                                           'Pick another address.')
    expect(cmdlet_request('New-Mailbox')).not_to have_been_made
  end

  it 'names the other recipient by its display name when it has one' do
    stub_cmdlet('Get-Recipient', output: [{ Name: '3f2a9c1e-7b4d-4e8a-9c61-2d5e8f0a7b13', DisplayName: 'Jane Doe',
                                            RecipientTypeDetails: 'UserMailbox', }],
                                 with: { Identity: 'support@contoso.com' })
    expect { run_action(input) }
      .to raise_error(IPaaS::Job::FailJob, "Address 'support@contoso.com' already belongs to UserMailbox 'Jane Doe'. " \
                                           'Pick another address.')
  end

  it 'fails when Exchange cannot say whether the address is in use' do
    stub_cmdlet_error('Get-Recipient', status: 500, code: 'InternalServerError', message: 'Server error.',
                                       with: { Identity: 'support@contoso.com' })
    expect { run_action(input) }
      .to raise_error(IPaaS::Job::FailJob, 'Get-Recipient failed with HTTP 500: Server error.')
  end

  it 'refuses an address that is not an SMTP address' do
    expect { run_action(input(address: 'support')) }
      .to raise_error(IPaaS::Job::FailJob, "Address 'support' is not an SMTP address such as jane@contoso.com.")
  end

  it 'refuses an owner that is blank' do
    expect { run_action(input(owners: ['jane@contoso.com', ' '])) }
      .to raise_error(IPaaS::Job::FailJob, 'Owner is empty.')
  end
end
