require 'spec_helper'

describe 'Microsoft Exchange Online Grant calendar delegate access Action', :action, :microsoft_exchange_online do
  let(:action_template_id) { '01a1f2c3-0296-72c4-a69e-0d7cfcaed557' }
  let(:calendar) { 'ceo@contoso.com:\\Kalender' }

  def input(overrides = {})
    { mailbox: 'ceo@contoso.com', user: 'jane@contoso.com', access_rights: 'Reviewer',
      sharing_permission: nil, }.merge(overrides)
  end

  let(:lookup) { { Identity: calendar, User: 'jane@contoso.com' } }

  def stub_no_entry(identity = 'jane@contoso.com')
    stub_cmdlet_error('Get-MailboxFolderPermission', status: 404, code: 'NotFound',
                                                     exception: 'UserNotFoundInPermissionEntryException',
                                                     with: { Identity: calendar, User: identity })
  end

  def stub_entry(entry, identity = 'jane@contoso.com')
    stub_cmdlet('Get-MailboxFolderPermission', output: [entry], with: { Identity: calendar, User: identity })
  end

  before do
    stub_recipient('jane@contoso.com', 'UserMailbox')
    stub_cmdlet('Get-MailboxFolderStatistics', output: [{ Name: 'Kalender', FolderType: 'Calendar' },
                                                        { Name: 'Geburtstage', FolderType: 'Birthdays' },],
                                               with: { Identity: 'ceo@contoso.com', FolderScope: 'Calendar' })
  end

  it 'finds the calendar by type, whatever its name, and adds the user' do
    stub_no_entry
    stub_cmdlet('Add-MailboxFolderPermission', output: [])
    output = run_action(input)
    expect(cmdlet_request('Get-MailboxFolderStatistics', { Identity: 'ceo@contoso.com', FolderScope: 'Calendar' }))
      .to have_been_made
    expect(cmdlet_request('Add-MailboxFolderPermission',
                          { Identity: calendar, User: 'jane@contoso.com',
                            AccessRights: ['Reviewer'], })).to have_been_made
    expect(output).to eq('mailbox' => 'ceo@contoso.com', 'user' => 'jane@contoso.com', 'calendar' => calendar,
                         'access_rights' => 'Reviewer', 'sharing_permission' => 'None', 'changed' => true)
  end

  it 'makes the user a delegate who sees private items when asked' do
    stub_no_entry
    stub_cmdlet('Add-MailboxFolderPermission', output: [])
    run_action(input(access_rights: 'Editor', sharing_permission: 'Delegate and private items'))
    expect(cmdlet_request('Add-MailboxFolderPermission',
                          { Identity: calendar, User: 'jane@contoso.com', AccessRights: ['Editor'],
                            SharingPermissionFlags: 'Delegate,CanViewPrivateItems', })).to have_been_made
  end

  it 'changes the rights of a user who already has other rights, without sharing flags, which need Editor' do
    stub_entry({ AccessRights: ['AvailabilityOnly'] })
    stub_cmdlet('Set-MailboxFolderPermission', output: [])
    expect(run_action(input)['changed']).to be(true)
    expect(cmdlet_request('Set-MailboxFolderPermission',
                          { Identity: calendar, User: 'jane@contoso.com', AccessRights: ['Reviewer'] }))
      .to have_been_made
    expect(cmdlet_request('Add-MailboxFolderPermission')).not_to have_been_made
  end

  it 'makes a user with other rights an Editor delegate' do
    stub_entry({ AccessRights: ['Reviewer'] })
    stub_cmdlet('Set-MailboxFolderPermission', output: [])
    run_action(input(access_rights: 'Editor', sharing_permission: 'Delegate'))
    expect(cmdlet_request('Set-MailboxFolderPermission',
                          { Identity: calendar, User: 'jane@contoso.com', AccessRights: ['Editor'],
                            SharingPermissionFlags: 'Delegate', })).to have_been_made
  end

  it 'takes delegate status away when the step asks for None, which Exchange keeps unless told' do
    stub_entry({ AccessRights: ['Editor'], SharingPermissionFlags: 'Delegate' })
    stub_cmdlet('Set-MailboxFolderPermission', output: [])
    expect(run_action(input(access_rights: 'Editor'))['changed']).to be(true)
    expect(cmdlet_request('Set-MailboxFolderPermission',
                          { Identity: calendar, User: 'jane@contoso.com', AccessRights: ['Editor'],
                            SharingPermissionFlags: 'None', })).to have_been_made
  end

  it 'moves a delegate to Reviewer without sharing flags, which takes delegate status away' do
    stub_entry({ AccessRights: ['Editor'], SharingPermissionFlags: 'Delegate' })
    stub_cmdlet('Set-MailboxFolderPermission', output: [])
    expect(run_action(input)['changed']).to be(true)
    expect(cmdlet_request('Set-MailboxFolderPermission',
                          { Identity: calendar, User: 'jane@contoso.com', AccessRights: ['Reviewer'] }))
      .to have_been_made
  end

  it 'reads a sharing flag of None as no flags' do
    stub_entry({ AccessRights: ['Editor'], SharingPermissionFlags: 'None' })
    expect(run_action(input(access_rights: 'Editor'))['changed']).to be(false)
  end

  [%w[Default everyone in the organization], %w[anonymous anonymous users]].each do |entry, *who|
    it "refuses the built-in #{entry} entry, which stands for #{who.join(' ')}" do
      expect { run_action(input(user: entry, access_rights: 'Owner')) }
        .to raise_error(IPaaS::Job::FailJob, "User '#{entry}' is the calendar's built-in #{entry.capitalize} entry, " \
                                             "which stands for #{who.join(' ')}. Name a person.")
      expect(cmdlet_request('Get-MailboxFolderStatistics')).not_to have_been_made
    end
  end

  it 'changes nothing when the user already has exactly these rights' do
    stub_entry({ AccessRights: ['Reviewer'], SharingPermissionFlags: nil })
    expect(run_action(input)['changed']).to be(false)
    expect(cmdlet_request('Set-MailboxFolderPermission')).not_to have_been_made
  end

  it 'compares delegate flags whatever order Exchange lists them in' do
    stub_cmdlet('Get-MailboxFolderPermission',
                output: [{ AccessRights: ['Editor'], SharingPermissionFlags: 'CanViewPrivateItems, Delegate' }],
                with: lookup)
    expect(run_action(input(access_rights: 'Editor', sharing_permission: 'Delegate and private items'))['changed'])
      .to be(false)
  end

  [%w[support@contoso.com UserMailbox SharedMailbox], %w[team@contoso.com MailUniversalDistributionGroup]]
    .each do |identity, type, details|
      it "refuses a #{details || type} before it touches the calendar, as Exchange gives it no calendar access" do
        stub_recipient(identity, type, details || type)
        expect { run_action(input(user: identity)) }
          .to raise_error(IPaaS::Job::FailJob, "User '#{identity}' has recipient type #{details || type}. Exchange " \
                                               'gives calendar access only to a user mailbox, a mail user or a ' \
                                               'mail-enabled security group.')
        expect(cmdlet_request('Get-MailboxFolderStatistics')).not_to have_been_made
      end
    end

  let(:rule) do
    'This step gives calendar access to a user mailbox, a mail user, a guest or a mail-enabled security group, and ' \
      'changes an entry a room or equipment mailbox already has.'
  end

  [%w[room@contoso.com RoomMailbox], %w[beamer@contoso.com EquipmentMailbox]].each do |identity, details|
    it "adds no new calendar entry for a #{details}, by the step's own rule" do
      stub_recipient(identity, 'UserMailbox', details)
      stub_no_entry(identity)
      expect { run_action(input(user: identity)) }
        .to raise_error(IPaaS::Job::FailJob, "User '#{identity}' has recipient type #{details}. #{rule}")
      expect(cmdlet_request('Add-MailboxFolderPermission')).not_to have_been_made
    end
  end

  it 'reports no change for a room that already has the rights, as nothing needs granting' do
    stub_recipient('room@contoso.com', 'UserMailbox', 'RoomMailbox')
    stub_entry({ AccessRights: ['Reviewer'] }, 'room@contoso.com')
    expect(run_action(input(user: 'room@contoso.com'))['changed']).to be(false)
    expect(cmdlet_request('Set-MailboxFolderPermission')).not_to have_been_made
  end

  [['room@contoso.com', 'RoomMailbox', ['AvailabilityOnly'], 'Reviewer', {}],
   ['room@contoso.com', 'RoomMailbox', ['Reviewer'], 'Editor', { SharingPermissionFlags: 'None' }],
   ['beamer@contoso.com', 'EquipmentMailbox', ['AvailabilityOnly'], 'Reviewer', {}],]
    .each do |identity, details, current, rights, flags|
      it "changes the entry a #{details} already has from #{current.first} to #{rights}, as Exchange holds it" do
        stub_recipient(identity, 'UserMailbox', details)
        stub_entry({ AccessRights: current }, identity)
        stub_cmdlet('Set-MailboxFolderPermission', output: [])
        expect(run_action(input(user: identity, access_rights: rights))['changed']).to be(true)
        expect(cmdlet_request('Set-MailboxFolderPermission', { Identity: calendar, User: identity,
                                                               AccessRights: [rights], **flags, })).to have_been_made
      end
    end

  it 'refuses to make a room that already reads the calendar a delegate' do
    stub_recipient('room@contoso.com', 'UserMailbox', 'RoomMailbox')
    stub_entry({ AccessRights: ['Reviewer'] }, 'room@contoso.com')
    expect { run_action(input(user: 'room@contoso.com', access_rights: 'Editor', sharing_permission: 'Delegate')) }
      .to raise_error(IPaaS::Job::FailJob, "Sharing permission Delegate sends the mailbox's meeting requests to " \
                                           "'room@contoso.com', so it needs a user mailbox, not recipient type " \
                                           'RoomMailbox.')
    expect(cmdlet_request('Set-MailboxFolderPermission')).not_to have_been_made
  end

  [%w[DiscoveryMailbox UserMailbox], %w[SchedulingMailbox UserMailbox], [nil, 'UserMailbox']].each do |details, type|
    it "refuses to change an entry a #{details || 'mailbox of unknown type'} already has" do
      stub_cmdlet('Get-Recipient', output: [{ Name: 'x', RecipientType: type, RecipientTypeDetails: details }.compact],
                                   with: { Identity: 'x@contoso.com' })
      stub_entry({ AccessRights: ['AvailabilityOnly'] }, 'x@contoso.com')
      expect { run_action(input(user: 'x@contoso.com', access_rights: 'Owner')) }
        .to raise_error(IPaaS::Job::FailJob, "User 'x@contoso.com' has recipient type #{details || 'unknown'}. #{rule}")
      expect(cmdlet_request('Set-MailboxFolderPermission')).not_to have_been_made
    end
  end

  it 'reports no change for an unlisted mailbox type whose entry already matches, without refusing it' do
    stub_recipient('x@contoso.com', 'UserMailbox', 'DiscoveryMailbox')
    stub_entry({ AccessRights: ['Reviewer'] }, 'x@contoso.com')
    expect(run_action(input(user: 'x@contoso.com'))['changed']).to be(false)
  end

  it 'refuses a user whose type Exchange does not report' do
    stub_cmdlet('Get-Recipient', output: [{ Name: 'Odd' }], with: { Identity: 'odd@contoso.com' })
    expect { run_action(input(user: 'odd@contoso.com')) }
      .to raise_error(IPaaS::Job::FailJob, /\AUser 'odd@contoso.com' has recipient type unknown\./)
    expect(cmdlet_request('Get-MailboxFolderStatistics')).not_to have_been_made
  end

  it 'refuses an address that no recipient in the tenant holds' do
    stub_cmdlet_error('Get-Recipient', status: 404, exception: 'ManagementObjectNotFoundException',
                                       with: { Identity: 'x@partner.com' })
    expect { run_action(input(user: 'x@partner.com')) }
      .to raise_error(IPaaS::Job::FailJob, "User 'x@partner.com' is not a recipient in this tenant.")
    expect(cmdlet_request('Get-MailboxFolderStatistics')).not_to have_been_made
  end

  it 'gives a mail-enabled security group calendar access' do
    stub_recipient('assistants@contoso.com', 'MailUniversalSecurityGroup')
    stub_no_entry('assistants@contoso.com')
    stub_cmdlet('Add-MailboxFolderPermission', output: [])
    expect(run_action(input(user: 'assistants@contoso.com'))['changed']).to be(true)
    expect(cmdlet_request('Add-MailboxFolderPermission', { Identity: calendar, User: 'assistants@contoso.com',
                                                           AccessRights: ['Reviewer'], })).to have_been_made
  end

  [%w[partner@fabrikam.com MailUser], %w[guest@fabrikam.com GuestMailUser]].each do |identity, details|
    it "gives a #{details} calendar access" do
      stub_recipient(identity, 'MailUser', details)
      stub_no_entry(identity)
      stub_cmdlet('Add-MailboxFolderPermission', output: [])
      run_action(input(user: identity))
      expect(cmdlet_request('Add-MailboxFolderPermission', { Identity: calendar, User: identity,
                                                             AccessRights: ['Reviewer'], })).to have_been_made
    end
  end

  [['assistants@contoso.com', 'MailUniversalSecurityGroup', 'MailUniversalSecurityGroup', 'Delegate'],
   ['partner@fabrikam.com', 'MailUser', 'MailUser', 'Delegate'],
   ['guest@fabrikam.com', 'MailUser', 'GuestMailUser', 'Delegate and private items'],]
    .each do |identity, type, details, name|
      it "refuses #{name} for a #{details}, as only a user mailbox receives the meeting requests" do
        stub_recipient(identity, type, details)
        stub_no_entry(identity)
        expect { run_action(input(user: identity, access_rights: 'Editor', sharing_permission: name)) }
          .to raise_error(IPaaS::Job::FailJob, "Sharing permission #{name} sends the mailbox's meeting requests to " \
                                               "'#{identity}', so it needs a user mailbox, not recipient type " \
                                               "#{details}.")
        expect(cmdlet_request('Add-MailboxFolderPermission')).not_to have_been_made
      end
    end

  it 'refuses to make a group that already reads the calendar a delegate' do
    stub_recipient('assistants@contoso.com', 'MailUniversalSecurityGroup')
    stub_entry({ AccessRights: ['Reviewer'] }, 'assistants@contoso.com')
    expect do
      run_action(input(user: 'assistants@contoso.com', access_rights: 'Editor', sharing_permission: 'Delegate'))
    end.to raise_error(IPaaS::Job::FailJob, "Sharing permission Delegate sends the mailbox's meeting requests to " \
                                            "'assistants@contoso.com', so it needs a user mailbox, not recipient " \
                                            'type MailUniversalSecurityGroup.')
    expect(cmdlet_request('Set-MailboxFolderPermission')).not_to have_been_made
  end

  it 'reports no change for a group that already is an Editor delegate' do
    stub_recipient('assistants@contoso.com', 'MailUniversalSecurityGroup')
    stub_entry({ AccessRights: ['Editor'], SharingPermissionFlags: 'Delegate' }, 'assistants@contoso.com')
    output = run_action(input(user: 'assistants@contoso.com', access_rights: 'Editor', sharing_permission: 'Delegate'))
    expect(output['changed']).to be(false)
    expect(cmdlet_request('Set-MailboxFolderPermission')).not_to have_been_made
  end

  it 'refuses a delegate sharing permission without the Editor right' do
    expect { run_action(input(sharing_permission: 'Delegate')) }
      .to raise_error(IPaaS::Job::FailJob, 'Sharing permission Delegate needs the Editor access right, not Reviewer.')
  end

  it 'fails when the mailbox has no calendar folder' do
    stub_cmdlet('Get-MailboxFolderStatistics', output: [{ Name: 'Inbox', FolderType: 'Inbox' }],
                                               with: { Identity: 'ceo@contoso.com', FolderScope: 'Calendar' })
    expect do
      run_action(input)
    end.to raise_error(IPaaS::Job::FailJob, "Mailbox 'ceo@contoso.com' has no calendar folder.")
  end

  it 'fails when Exchange cannot read the folder permissions' do
    stub_cmdlet_error('Get-MailboxFolderPermission', status: 500, code: 'InternalServerError',
                                                     message: 'Server error.', with: lookup)
    expect { run_action(input) }
      .to raise_error(IPaaS::Job::FailJob, 'Get-MailboxFolderPermission failed with HTTP 500: Server error.')
  end
end
