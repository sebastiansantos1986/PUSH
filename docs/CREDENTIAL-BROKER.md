# Installation authorization and the credential broker

**By Sebastian Santos** · Attribution ID: `PUSH-DEV-SEBASTIAN-SANTOS`

On Apple silicon, `softwareupdate` and `startosinstall` need the password of a volume-owner account with a Secure Token. This page describes where PUSH Client gets that authorization, and the server contract for a credential broker.

## What changed in the pre-pilot security update

Earlier clients could hold a Jamf Pro API client (ID and secret) on every Mac and use it to read the local admin (LAPS) password from Jamf. That API client can read the LAPS password of **every** Mac, so one compromised Mac exposed all of them. Earlier clients could also read a plain-text password from `config.yaml`.

Both options are removed:

- Client Macs never hold Jamf API credentials. `jamf.clientId`, `jamf.accountName`, `jamf.computerId` and any `laps:` section are ignored. PUSH logs: *"Jamf API credentials are not allowed on client Macs; use user authorization…"*. `push-cli jamf set-laps-secret`, `jamf test-laps`, `mdm push` and `mdm download` refuse to run.
- Configuration loading **fails** if any credential-like key is present, even with an empty value. Examples: `password`, `localPassword`, `accountPassword`, `clientSecret`, `secret`, `token`, `accessToken`, `apiKey`, and any key ending in `password`, `passwd`, `secret`, `token`, `apikey`, `privatekey` or `passphrase`. The error lists the keys, never the values. UI wording such as `ui.passwordPromptMessage` and flags such as `update.requirePasswordOnAppleSilicon` stay allowed.

The package's postinstall deletes the legacy LAPS API secret from the System Keychain and scrubs `config.yaml`, Self Service profiles, `config-backups` and `/Library/Management/PUSH-backups`. For each file that holds a credential key, it first restricts the file to root (mode 0600), then removes every credential key with its value (including multi-line values, credential comments and flow-style lines). It logs only the key paths, never values. The live config returns to its previous mode because push-ui reads it as the user; backups stay 0600. **Rotate every password or API secret that was ever stored on Macs**: earlier copies may have been readable by any local user.

YAML forms that PUSH's parser cannot read reliably (flow mappings or JSON, `<<` merge keys, `? ` complex keys, anchors and aliases) are refused in the same way as credential keys. `push-cli config show` also redacts the webhook URL and any value that looks like a secret.

## Authorization sources

`auth.credentialSources` is an ordered, comma-separated list. PUSH tries the sources in that order. The first credential found is checked locally (Open Directory, Secure Token) before it is used.

| Source | What it is |
| --- | --- |
| `userKeychain` | The logged-in user's own password, saved in their login Keychain after an earlier prompt. An invalid saved password is deleted. |
| `userPrompt` | Ask the logged-in user in their desktop session (push-ui). The password reaches the root worker through a private pipe. |
| `brokerURL` | Ask a credential broker (below) for a short-lived credential for this Mac only. |
| `systemKeychain` | An IT-provisioned local admin password in this Mac's System Keychain (`sudo push-cli auth set-password`), with `auth.localAccount`. Use a different password on each Mac. |

When `auth.credentialSources` is blank, PUSH uses `userKeychain,userPrompt`: the logged-in user authorizes their own Mac. `auth.promptUserForInstall` no longer changes this default. `systemKeychain` is used only when it is listed explicitly, and `push-cli config validate` then warns: a local admin password stored on each Mac is often the same on every Mac, so one compromised Mac exposes all of them. This default is an owner decision; it is set in one place (`CredentialSourcePolicy.defaultSources` in `push-cli/CredentialBroker.swift`). To avoid user prompts, list the sources explicitly, for example `brokerURL` or `systemKeychain` with a unique password per Mac. An unknown or repeated entry makes the list invalid. PUSH then uses no source and leaves the installation for IT. `push-cli config validate` reports the problem.

Passwords go to the installer only on stdin. They never go into command arguments, YAML, logs, notifications, webhooks, crash output or state files.

## Broker configuration

```yaml
auth:
  credentialSources: "brokerURL,userKeychain,userPrompt"
broker:
  url: "https://broker.example.com/v1/push/credentials"
  caCertificatePath: "/Library/Management/PUSH/broker-ca.pem"
  identityLabel: "Ordinode Agent Identity"
  campaignID: "macos-26-2-pilot"
  timeoutSeconds: 20
```

| Key | Rule |
| --- | --- |
| `broker.url` | `https://` with a host. No user information, query or fragment. |
| `broker.caCertificatePath` | Absolute path of the CA certificate that must anchor the broker's server certificate (pinning). The file must be root-owned, must not be group- or world-writable, and no parent folder may be writable by others. |
| `broker.identityLabel` | Label of the client identity (certificate and non-exportable private key) in the System Keychain. Provision it with an MDM certificate payload (SCEP/ACME), never by copying a key. 1–128 printable characters. |
| `broker.campaignID` | 1–64 characters: `A–Z a–z 0–9 . _ -`. |
| `broker.timeoutSeconds` | 5–120. Default 20. |

**Status in this build.** The source interface, configuration validation, request building and strict response checks are implemented and tested. The network transport (`UnavailableCredentialBrokerTransport`) always reports *unavailable*. PUSH then moves on to the next configured source. A real transport ships only once a server implements this contract and both sides have been reviewed.

## Server contract (version 1)

### Transport

- HTTPS POST to `broker.url` with TLS 1.2 or later.
- **Mutual TLS.** The client presents the certificate named by `broker.identityLabel`. The server must authenticate it and map it to exactly one enrolled device. A request without a valid client certificate gets no credential.
- **Pinning.** The client trusts the server certificate only if it chains to the CA in `broker.caCertificatePath`. System trust is not used. The client follows no redirects.
- `Content-Type: application/json`, UTF-8. Request and response bodies are at most 16 KiB.

### Request

```json
{
  "version": 1,
  "serialNumber": "C02ABC123XYZ",
  "campaignID": "macos-26-2-pilot",
  "requestID": "6F9619FF-8B86-D011-B42D-00CF4FC964FF",
  "requestedAt": "2026-12-05T14:03:11Z",
  "clientVersion": "1.17.0"
}
```

The server must:

1. Check that `serialNumber` belongs to the device authenticated by the client certificate. The serial alone never authorizes anything.
2. Check that `campaignID` names an active, approved campaign that includes this device, and that the device still needs the update.
3. Rate-limit per device (suggested: at most 3 issued credentials per device per 24 hours) and record an audit event with device, campaign, request ID and outcome. Never record the credential.
4. Create or reset a credential that works **only on this Mac**: a local admin (or the Mac's own LAPS account) that is a volume owner with a Secure Token.

### Response (200)

```json
{
  "version": 1,
  "requestID": "6F9619FF-8B86-D011-B42D-00CF4FC964FF",
  "serialNumber": "C02ABC123XYZ",
  "account": "ordinode-update",
  "password": "…",
  "expiresAt": "2026-12-05T14:13:11Z",
  "credentialID": "cred_01HV…"
}
```

The client rejects the response, and uses no credential, if any of these is true:

- `version` is not 1, or `requestID` or `serialNumber` differ from the request.
- `account` is not a plain macOS short name (`A–Z a–z 0–9 _ . -`, not starting with `-` or `.`, at most 64 bytes).
- `password` is empty, longer than 4096 bytes, or contains a line break or NUL.
- `expiresAt` is not ISO 8601, is already past, or is more than **15 minutes** away.
- `credentialID` is missing, longer than 128 characters, or contains control characters.

Any other status, or a body the client cannot parse, means *unavailable*. The client logs only the reason, never the body.

### After use

- The client keeps the password in memory only. It overwrites its copy after the installer has read it from stdin, and never writes it anywhere.
- The server must **rotate** the credential when `expiresAt` passes, or earlier when the device reports the installation started. A Jamf LAPS "rotate after viewing" setting, or the Ordinode Agent, can do this.
- Credentials are never reused across devices or campaigns.

## Testing on a Mac

```bash
sudo push-cli config validate   # reports invalid sources or broker settings
sudo push-cli status            # shows the effective authorization order
push-cli jamf show-laps         # lists legacy Jamf API keys that are now ignored
sudo push-cli jamf clear-laps-secret
```
