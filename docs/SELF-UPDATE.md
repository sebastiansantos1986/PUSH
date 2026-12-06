# PUSH self-update

**By Sebastian Santos** · Attribution ID: `PUSH-DEV-SEBASTIAN-SANTOS`

`push-cli self-update` is **off by default**. Deliver PUSH packages with your MDM (Jamf, Ordinode or another management server). Turn self-update on only when no MDM can deliver PUSH.

## Settings

```yaml
selfUpdate:            # self_update: is also accepted
  enabled: true
update:
  teamID: "ABCDE12345" # team_id: is also accepted; required
  selfUpdateURL: "https://api.github.com/repos/<owner>/<repo>/releases/latest"
```

Self-update does nothing, and downloads nothing, unless all three are valid:

- `selfUpdate.enabled` is `true`.
- `update.teamID` is the 10-character Team ID of the **Developer ID Installer** certificate that signs PUSH packages.
- `update.selfUpdateURL` is an `https://` GitHub-style release API URL.

`push-cli config validate` reports missing or invalid values.

## What a release must contain

- `PUSH-Client-<version>.pkg`, signed with *Developer ID Installer: … (TEAMID)* and notarized. Staple the ticket so the check also works offline.
- `SHA256SUMS.txt` with exactly one line `<sha256>  PUSH-Client-<version>.pkg`.

The tag must be numeric (`v1.17.0` or `1.17.0`). Local test packages are ad-hoc signed and unsigned, so self-update refuses them by design.

## What the client checks

1. It reads the release over HTTPS. Redirects must stay on HTTPS.
2. It refuses to downgrade. `--force` only reinstalls the same version.
3. It downloads into a fresh directory, created with `mkdtemp` under `/Library/Management/PUSH` and owned by root with mode 0700. It never uses a fixed `/tmp` path. The directory is removed afterwards.
4. The package's SHA-256 must match `SHA256SUMS.txt`.
5. `pkgutil --check-signature` must report *signed by a developer certificate issued by Apple for distribution*. The leaf certificate must be *Developer ID Installer: … (TEAMID)*, chained through *Developer ID Certification Authority* to *Apple Root CA*.
6. `spctl --assess --type install` must report *accepted*, `source=Notarized Developer ID` and the same Team ID in `origin=`.
7. Only then does `/usr/sbin/installer -pkg … -target /` install it. Nothing else from the download is executed. Older versions ran the downloaded binary with `--version` as root; that step is gone.

If any check fails, nothing is installed and the reason is logged.

## Exit codes

- `push-cli self-update --check`: 1 means an update is available; 0 means up to date or self-update is disabled.
- `push-cli self-update`: 0 means installed, nothing newer, or disabled; 1 means refused or failed.
