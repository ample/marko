# Releasing Marko

The release workflow builds for **both** Apple Silicon and Intel and produces a
DMG that installs on any modern Mac with no Gatekeeper workarounds.

## One-time setup (required before the first release)

You need an Apple Developer Program membership. Create these as **repository
secrets** (Settings → Secrets and variables → Actions → New repository secret).

| Secret | What it is |
| --- | --- |
| `SIGN_IDENTITY` | Exact cert name, e.g. `Developer ID Application: Taylor MacDonald (5QB5JZB2EN)` |
| `MAC_CERT_P12` | Base64 of the Developer ID **Application** certificate + private key exported as `.p12` |
| `MAC_CERT_PASSWORD` | Password used when exporting that `.p12` |
| `KEYCHAIN_PASSWORD` | Any random string — only for the throwaway CI keychain |
| `ASC_API_KEY_P8` | Base64 of the App Store Connect API key `.p8` file |
| `ASC_KEY_ID` | Key ID from App Store Connect |
| `ASC_ISSUER_ID` | Issuer ID from App Store Connect |

### Export the certificate

1. Open **Keychain Access** → **My Certificates**.
2. Find `Developer ID Application: ... (5QB5JZB2EN)`; expand it so the private
   key is visible, select both.
3. Right-click → **Export 2 items…** → save as `marko-cert.p12`, set a password.
   The `.p12` must contain the private key — a `.cer` alone will not sign.
4. Get an **App Store Connect API key** with Developer (or App Manager) role:
   App Store Connect → Users and Access → Keys → Generate API Key. Download
   the `.p8` once and note the **Key ID** and **Issuer ID**.

```bash
# From the repo root, with `gh` authenticated (needs the `workflow` scope to
# push workflow files: gh auth refresh -h github.com -s workflow)
base64 -i marko-cert.p12 -o /tmp/cert.b64
gh secret set MAC_CERT_P12 < /tmp/cert.b64
base64 -i AuthKey_XXXXXXXXXX.p8 -o /tmp/key.b64
gh secret set ASC_API_KEY_P8 < /tmp/key.b64

gh secret set SIGN_IDENTITY --body "Developer ID Application: Taylor MacDonald (5QB5JZB2EN)"
gh secret set MAC_CERT_PASSWORD
gh secret set KEYCHAIN_PASSWORD
gh secret set ASC_KEY_ID
gh secret set ASC_ISSUER_ID
```

Never commit the `.p12`, `.p8`, or any password. `.gitignore` excludes build
outputs only; keep credential files outside the repo.

## Cutting a release

```bash
git tag v1.0.0
git push origin v1.0.0
```

That triggers `release.yml`. Or use **Actions → Release → Run workflow** and
supply a tag. The job:

1. Builds `Marko.app` universal (arm64 + x86_64) via `lipo`.
2. Signs app + DMG with the Developer ID, hardened runtime, secure timestamp.
3. Submits the DMG to `notarytool --wait`, staples and validates the ticket.
4. Runs `spctl -a -vv -t install` on the DMG and `spctl -a -vv -t exec` on the
   app — a hard failure if Gatekeeper would reject it.
5. Publishes a GitHub Release with `Marko.dmg` attached.

Watch it with `gh run list --workflow=release.yml` / `gh run view <id> --log-failed`.

## Downloading on another computer

Open the Release, download `Marko.dmg`, open it, drag **Marko** to Applications.
**If the repo is private**, that other computer must be signed into a GitHub
account with access to the repo. For a truly public download link:
`gh repo edit --visibility public`.

## Troubleshooting

- **`codesign` hangs forever.** The login keychain is locked and macOS is waiting
  on a private-key prompt. In CI this cannot happen: `ci-release.sh` creates its
  own unlocked keychain. Locally, run `security unlock-keychain` first, or just
  use the ad-hoc `./build.sh` (no identity).
- **"The signature does not include a secure timestamp."** Notarization requires
  `--timestamp`; both sign calls in `build.sh` / `package.sh` include it when
  `SIGN_IDENTITY` is set.
- **`notarytool` rejects: invalid / no signature.** Entitlements and hardened
  runtime must be on the app. `Marko.entitlements` grants `allow-jit` for
  WKWebView JavaScript.
- **"unable to find utility notarytool"** → `sudo xcode-select -s /Applications/Xcode.app`.
- **Tag push didn't trigger anything** → the workflow file must exist in the
  tagged commit, and the tag must match `v*`.
- **Gatekeeper still blocks** → `spctl -a -vv Marko.dmg` on the downloaded file;
  check `xcrun stapler validate -v Marko.dmg`.

## Runners

Workflows use `macos-15` (Apple Silicon, Xcode preinstalled). The binary is
universal, so the runner's architecture does not restrict the resulting DMG.

**Pitfall:** requesting a retired runner label (e.g. `macos-14`) does NOT queue or
error in the build — GitHub cancels the job within ~2s with zero steps and an
empty `runner_name`. If a run shows `cancelled` with no steps, check the
`runs-on` label first (`gh api repos/OWNER/REPO/actions/jobs/<id>` -> `labels`),
then billing/plan limits. Bump the label in both workflow files as GitHub
retires images.
