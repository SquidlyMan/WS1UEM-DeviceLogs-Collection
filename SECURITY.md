# Security policy

## Supported versions

Only the latest release is supported. Fixes go into the next release.

## Reporting a vulnerability

Report it privately: on the repository's **Security** tab choose **Report a vulnerability** ([direct link](https://github.com/SquidlyMan/WS1UEM-DeviceLogs-Collection/security/advisories/new)). Please do not open a public issue for it.

Never include a password, an `aw-tenant-code`, a session cookie, a profile file (`~/.ws1uemlogs/*.json`) or a real device log, in a report or in an issue. Replace tenant numbers, device names, serial numbers and user names.

This is a community project, kept up on a best-effort basis, with no promised response time. A vulnerability in Workspace ONE UEM itself goes to [Omnissa Security Response](https://www.omnissa.com/omnissa-security-response).

## How the tool handles secrets

| Secret | In memory | On disk | In logs and on screen |
|---|---|---|---|
| Admin password | For the run | Only in a profile you save, **as plain text** | Masked |
| `aw-tenant-code` | For the run | Only in a profile you save, **as plain text** | Masked |
| Console session cookie | For the run | Never | Masked |

- **Profiles** are in `~/.ws1uemlogs/`. The file is readable by your account only: mode `600` on macOS and Linux, an owner-only ACL on Windows. Anyone who can act as your account can read it. Not saving a profile is a supported way to work ([secret store example](docs/Implementation-Examples.md#keep-the-password-in-a-secret-store)).
- **Command line.** `-Password` and `-TenantCode` can end up in shell history, and in the process list when `pwsh` is started with them. Prefer a profile, `-PromptPassword` or a secret store.
- **`-SaveConfig`** writes only after the sign-in and a device lookup have worked. `-Setup` and the wizard save what you typed without checking it.
- **Rejected sign-in.** The first `401` ends the run, because more attempts could lock the account.
- **Connections** go only to the API host and the console host you configure. Certificates are checked, and there is no switch to turn that off.
- **Not masked:** the admin's user name, device names, ids, serial numbers, and the name of the local account that ran the tool. `-DumpAttachmentHtml` also saves the console's attachment page as it is. Look through these files before you share them.
- **The logs you download** can contain personal data and network details of the device and its user.
