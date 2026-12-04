# Releasing Marko

The release workflow builds for **both** Apple Silicon and Intel and produces a
DMG that installs on any modern Mac with no Gatekeeper workarounds.

## One-time setup (required before the first release)

You need an Apple Developer Program membership. Create these as **repository
secrets** in `ample/marko` (Settings → Secrets and variables → Actions →
New repository secret).

| Secret | What it is |
| --- | --- |
| `SIGN_IDENTITY` | Exact cert name, e.g. `Developer ID Application: Taylor MacDonald (5QB5JZB2EN)` |
| `MAC_CERT_P12` | Base64 of the Developer ID **Application** certificate + private key exported as `.p12` |
| `MAC_CERT_PASSWORD` | Password used when exporting that `.p12` |
| `KEYCHAIN_PASSWORD` | Any random string — only for the throwaway CI keychain |
| `ASC_API_KEY_P8` | Base64 of the App Store Connect API key `.p8` file |
| `ASC_KEY_ID` | Key ID from App Store Connect |
| `ASC_ISSUER_ID` | Issuer ID from App Store Connect |

### Where the `.p12` comes from

Apple never gives you a `.p12`. It publishes only the public `.cer`; the private
key lives on the Mac where the Certificate Signing Request was made. A `.p12`
is just that cert + private key bundled together, so export it from **this
Mac**. It's already installed:

```
security find-identity -v -p codesigning
# 1) C42B934B86CB37617EC53E3B6FD19249A76E8552 "Developer ID Application: Taylor MacDonald (5QB5JZB2EN)"
#    1 valid identities found
```

"1 valid identities found" means the private key is present. Exporting it
requires your login keychain password, so do it yourself in the GUI.

1. Open **Keychain Access** (`/Applications/Utilities`), select the **login**
   keychain → **My Certificates**.
2. Find `Developer ID Application: Taylor MacDonald (5QB5JZB2EN)`. Expand the
   disclosure triangle — you must see a private key nested underneath.
3. Select **both** the certificate and the private key → right-click →
   **Export 2 items…**.
4. Save as `marko-cert.p12` **outside the repo** (e.g. `~/Desktop`). Format:
   **Personal Information Exchange (.p12)**. Set a password — that becomes
   `MAC_CERT_PASSWORD`. macOS asks for your login keychain password to allow
   the export; that's normally your Mac account password.

If there is no private key under the cert, it was created on another Mac and
the key isn't here. Either export it there, or create a new **Developer ID
Application** certificate at developer.apple.com (needs a fresh CSR from
Keychain Access → Certificate Assistant, and Account Holder-level access),
install the downloaded `.cer`, then export as above.

### App Store Connect API key

App Store Connect → Users and Access → Keys → Generate API Key, with role
**Developer** or **App Manager**. Download the `.p8` once (Apple won't show it
again). It must belong to the **same team** as the certificate
(`5QB5JZB2EN`) or notarization is rejected. Note the **Key ID** and **Issuer
ID** on that page.

```bash
# From the repo root. -R is explicit because the repo lives in the ample org.
base64 -i ~/Desktop/marko-cert.p12 -o /tmp/cert.b64
gh secret set MAC_CERT_P12 -R ample/marko < /tmp/cert.b64
base64 -i ~/Downloads/AuthKey_XXXXXXXXXX.p8 -o /tmp/key.b64
gh secret set ASC_API_KEY_P8 -R ample/marko < /tmp/key.b64

gh secret set SIGN_IDENTITY -R ample/marko --body "Developer ID Application: Taylor MacDonald (5QB5JZB2EN)"
gh secret set MAC_CERT_PASSWORD -R ample/marko
gh secret set KEYCHAIN_PASSWORD -R ample/marko   # any random string: openssl rand -base64 24
gh secret set ASC_KEY_ID -R ample/marko
gh secret set ASC_ISSUER_ID -R ample/marko
```

`KEYCHAIN_PASSWORD` is **not** your Mac password and **not** the `.p12`
password — it's an arbitrary string for the throwaway keychain CI creates on
the runner.

Never commit the `.p12`, `.p8`, or any password. `.gitignore` excludes build
outputs only; keep credential files outside the repo.

## Cutting a release

The DMG is named `Marko-<version>.dmg` (e.g. `Marko-1.2.1.dmg`) and the same
version is stamped into `CFBundleShortVersionString` and `CFBundleVersion`.
The version comes from the tag (`v1.2.1` -> `1.2.1`); for local ad-hoc builds it
comes from the checked-in `VERSION` file, so bump that alongside any release.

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
