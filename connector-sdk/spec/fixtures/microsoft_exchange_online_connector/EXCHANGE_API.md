# How the connector calls Exchange Online

Microsoft Graph cannot change mailbox permissions or distribution list membership, and the connector sandbox cannot
run PowerShell. The connector therefore sends each Exchange cmdlet as JSON to Exchange Online's cmdlet endpoint: the
endpoint the official `ExchangeOnlineManagement` PowerShell module itself calls for every cmdlet since version 3.0.
Microsoft does not document it for direct use. Set automatic replies is the exception; it calls Microsoft Graph.

## Endpoint

```text
POST {exchange host}/adminapi/beta/{tenant id}/InvokeCommand
Authorization: Bearer <app-only token for the Exchange host>
Content-Type: application/json
Accept: application/json
X-ResponseFormat: json
X-AnchorMailbox: APP:SystemMailbox{bb558c35-97f1-4cb9-8ff7-d53741dc928c}@{tenant id}
```

| Cloud | Exchange host (token resource and endpoint) | Login host |
|---|---|---|
| Global | `https://outlook.office365.com` | `https://login.microsoftonline.com` |
| US Government GCC High | `https://outlook.office365.us` | `https://login.microsoftonline.us` |
| US Government DoD | `https://outlook-dod.office365.us` | `https://login.microsoftonline.us` |
| China | `https://partner.outlook.cn` | `https://login.chinacloudapi.cn` |

The token is a client-credentials token for `{exchange host}/.default`; the app needs the application permission
**Exchange.ManageAsApp** with admin consent, and an Exchange role for its service principal. The Admin API's
`Exchange.AdminAPI.ManageAsApp` permission does not open this endpoint. The connector waits up to 60 seconds (5 to
connect).

## Request body

```json
{
  "CmdletInput": {
    "CmdletName": "Set-Mailbox",
    "Parameters": {
      "Identity": "bob@contoso.com",
      "EmailAddresses": { "add": ["smtp:robert@contoso.com"], "@odata.type": "#Exchange.GenericHashTable" },
      "AccessRights": ["FullAccess"],
      "AccessRights@odata.type": "#Collection(String)"
    }
  }
}
```

A hash parameter (add and remove lists) is marked `#Exchange.GenericHashTable`; a list of strings gets a sibling
`<name>@odata.type: #Collection(String)`. A `null` parameter clears the value (`ForwardingSmtpAddress: null`).

## Responses

**Success, 200**: OData, the cmdlet's output objects in `value` (absent or empty for cmdlets that output nothing).
The connector drops every key holding `@` (`@odata.context`, `Name@odata.type`, ...) before the actions read them. A
200 whose body is not JSON fails the step, so a proxy or sign-in page is never read as an empty answer.

```json
{ "@odata.context": "...", "value": [ { "Identity": "support", "User": "jane@contoso.com", "AccessRights": ["FullAccess"] } ] }
```

**Failure**: an HTTP error status with an OData error. The first detail reads `Ex<id>|<namespace>.<Exception>|<text>`;
the connector matches the exception's short name.

| Exception | Status | Read as |
|---|---|---|
| `ManagementObjectNotFoundException` | 404 | no such recipient (an address is free, a forwarding target is missing); for a mailbox, user or list a step needs, the step fails with "was not found in Exchange Online" |
| `MemberAlreadyExistsException` | 400 | the user already is a member |
| `MemberNotFoundException` | 404 | the user is not a member |
| `UserNotFoundInPermissionEntryException` | 404 | the user has no entry on the folder |
| `RecipientTaskException` | 400 | a refusal, such as a hold on a mailbox without the licence; fails the step |

```json
{ "error": { "code": "NotFound", "message": "Error executing cmdlet",
  "details": [ { "code": "Context", "target": "",
    "message": "Ex6F9304|Microsoft.Exchange.Configuration.Tasks.ManagementObjectNotFoundException|The operation couldn't be performed because object 'x' couldn't be found on '...'." } ] } }
```

| Status | Connector |
|---|---|
| 401 | Fails, naming Exchange.ManageAsApp, admin consent, Tenant ID and Cloud |
| 403 | Fails, naming the Exchange role of the service principal |
| 429 | Pauses the step for `Retry-After` (60 s without it) |
| 503 | Pauses the step for `Retry-After` (60 s without it) |
| 502, 504 | A read pauses for `Retry-After` (60 s without it). A change fails: its answer was lost, so it may have been applied |
| No answer in time (read timeout) | A read pauses for 30 s. A change fails, as for 502 and 504 |
| Connection dropped after the request went out (reset, end of file, or a TLS error while reading: "SSL_read") | A read pauses for 30 s. A change fails, as for 502 and 504 |
| TLS handshake refused (any "SSL_connect" failure not listed as cut below, such as "certificate verify failed", "wrong version number", "unrecognized name", "no protocols available" or an alert such as "handshake failure") | Fails at once: running again would not help |
| No connection opened (refused, DNS, connect timeout: "Failed to open TCP connection"; TLS handshake timeout: "Net::OpenTimeout"; TLS handshake cut: "SSL_connect SYSCALL", "SSL_connect ... unexpected eof while reading", "... - SSL_connect", or the server's own alert "internal error") | Pauses the step for 30 s: nothing reached Exchange |
| Sign-in answers 429 or 5xx, or does not answer | Pauses the step for 30 s; refused credentials fail at once |
| Other | Fails with the status, the exception and the message, unless the action treats the exception as "already so" |

Each Exchange call gives up after 5 seconds to connect and 60 to answer, each Graph call after 5 and 30. iPaaS stops
an action after 90 seconds in all, so a step whose calls are each slow can still be stopped; it then fails with
"Maximum time per action exceeded" and does not say whether its change was applied.

A change whose answer is lost fails with "the change may have been applied" instead of running again, because a second
run would see the change and report `changed: false` for it. Microsoft Graph (automatic replies) follows the same
rules. Changes made after the admin grants a permission or a role reach the connector within an hour, when its cached
token expires.

## Shapes in Exchange's answers

- `AccessRights` is a list whose items may join several rights: `["FullAccess, ReadPermission"]`.
- `GrantSendOnBehalfTo` and `ForwardingAddress` name each recipient by its `Name`, which in newer tenants is its
  Entra object ID. The connector matches a recipient by name, identity, primary address or object ID, never by display
  name, which two people can share.
- `EmailAddresses` reads `["smtp:alias@...", "SMTP:primary@..."]`; upper-case `SMTP` is the primary address.
- `ForwardingSmtpAddress` reads `"smtp:user@..."`. Exchange ignores it while `ForwardingAddress` is set, so the
  connector sets `ForwardingAddress` and clears `ForwardingSmtpAddress`.
- `SharingPermissionFlags` is a string, `"Delegate, CanViewPrivateItems"`, or null. Exchange accepts the parameter
  with the Editor right only (HTTP 500 otherwise). With Editor, leaving it out keeps a delegate a delegate and only
  `None` takes it away; moving to any other right takes delegate status away by itself.
- Every calendar carries the built-in entries `Default` (the whole organization) and `Anonymous`.
- `TotalItemSize` reads `"11.74 KB (12,020 bytes)"`; the byte count is the exact part.
- `LitigationHoldDuration` reads `"30.00:00:00"` or `"Unlimited"`.
- Booleans may come as `true` or as the string `"True"`.

## Exchange behaviour the actions rely on

- Switching litigation hold on records the caller as `LitigationHoldOwner` and ignores an owner in the same call; an
  owner set while the hold is on is kept. The connector sets the owner in a second call. On a mailbox already on hold
  it sends only the duration or comment that differ, never `LitigationHoldEnabled` again, so the hold keeps its date
  and owner.
- A mailbox's type reads as before for 4 to 11 seconds after `Set-Mailbox -Type` answers. Convert to shared reads it
  again until it reads `SharedMailbox`, for at most 30 seconds (and 300 reads), so a step after it sees the new type. A
  read that is throttled or fails in any way while it waits ends the wait: the conversion was made, so the step
  still reports it.
- `ComplianceTagHoldApplied` marks items kept by a retention label; Convert to shared refuses such a mailbox like
  one on hold.
- `DelayHoldApplied` and `DelayReleaseHoldApplied` mark a delay hold, which Exchange keeps for 30 days after a hold is
  removed, and longer while the user account is disabled; Convert to shared refuses such a mailbox like one on hold.
- `Add-MailboxPermission -User` and `Get-MailboxPermission -User` answer 404 "User or group ... wasn't found" for a
  distribution list. Create shared mailbox takes an owner whose `RecipientType` is `UserMailbox`, `MailUser` or
  `MailUniversalSecurityGroup`, and checks every owner before it creates the mailbox. A guest is a `MailUser`.
  Microsoft documents that auto-mapping reaches a user granted directly, not the members of a group.
- `InPlaceHolds` entries starting with `-` (such as `-mbx<GUID>`) exclude the mailbox from an organization-wide
  retention policy; they are not holds. Neither are retention policy entries ending in `:1` (`mbx<GUID>:1`), which
  delete items or publish retention labels; a label that retains items sets `ComplianceTagHoldApplied` instead.
  Entries ending in `:2` or `:3` hold items.
- A mailbox synchronized from on-premises Active Directory (`IsDirSynced`) takes its Exchange attributes from there,
  unless `IsExchangeCloudManaged` is true (cloud management of Exchange attributes, generally available in Global, GCC
  High and DoD). Hide from address list, Add email alias and Convert to shared refuse a synchronized mailbox that is
  not managed in the cloud. Converting one in Exchange Online only is undone by synchronization, and Exchange then
  disconnects the unlicensed user mailbox; Microsoft's fix is `Set-RemoteMailbox -Type Shared` on premises, then
  `Set-Mailbox -Type Shared` in Exchange Online.
- A reply message set in plain text through Graph reads back as sent. Microsoft documents that
  `Set-MailboxAutoReplyConfiguration` stores plain text inside `<html>` and `<body>` tags; Set automatic replies
  ignores those tags when it compares.
- Folder permissions take a user mailbox, a mail user or a mail-enabled security group. For a shared mailbox or a
  distribution list `Add-`, `Get-` and `Set-MailboxFolderPermission -User <SMTP address>` answer 400
  `InvalidExternalUserIdException` ("not valid SMTP address"), and by object ID `Add-` answers 400
  `InvalidInternalUserIdException`. An entry granted before the user was converted to shared stays, but can no longer be
  read by address. Grant calendar delegate checks the user with `Get-Recipient` and refuses those before it reads the
  calendar. Room and equipment mailboxes also read `RecipientType` `UserMailbox`; whether Exchange gives them calendar
  access has not been seen on a tenant, so the step adds no new entry for them; it changes an entry that exists, as
  that shows Exchange holds one. Any other mailbox type (discovery, scheduling, linked, remote, or none reported) is
  refused. It grants Delegate (which forwards the mailbox's meeting requests) to a user mailbox only. These are the
  step's rules: an entry that already matches is reported as no change.
- Granting calendar Delegate also adds the user to the mailbox's `GrantSendOnBehalfTo`; removing the folder permission
  removes that entry too.
- Calendar folder permission changes take 8 to 12 seconds; other changes a few seconds.

## Still to confirm

- The GCC High, DoD and China hosts.
- A mailbox synchronized from on-premises Active Directory.
- Changing the duration or comment of a hold already in place, sent without `LitigationHoldEnabled`.
