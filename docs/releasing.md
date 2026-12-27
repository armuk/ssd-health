# Releasing

`scripts/package` makes a signed disk image that opens on any Mac with macOS 14 or later.

## Once

This needs a paid Apple Developer Program membership.

Don't keep the certificate on a Mac account that runs GitHub build jobs. A job could use it to sign other
software. Never add a self-hosted runner to this repository, because strangers' pull requests could run on it.

1. **Make the certificate.** In Xcode, open Settings, then Accounts. Add your Apple Account, select
   your team, choose Manage Certificates, then add a **Developer ID Application** certificate.
   Only the account holder can make one.
2. **Make an app-specific password** at <https://account.apple.com>, under Sign-In and Security.
3. **Save it in the keychain.** The command asks for the password. Your team ID is on the
   membership page at <https://developer.apple.com/account>.

   ```sh
   xcrun notarytool store-credentials ssd-health --apple-id YOUR_APPLE_ACCOUNT --team-id YOUR_TEAM_ID
   ```

## Each release

1. Change the number in `VERSION`, commit, and merge it to `main`. The script stops if your copy differs
   from `main` on GitHub.
2. Run `scripts/package`. Apple checks the app and then the disk image, usually in a few minutes each.
3. Publish the disk image and its checksum:

   ```sh
   version="$(cat VERSION)"
   gh release create "v$version" --target "$(git rev-parse HEAD)" --generate-notes \
       "dist/SSD-Health-$version.dmg" "dist/SSD-Health-$version.dmg.sha256"
   ```

The tag must be `v` and the version, such as `v1.4.0`, because installed copies compare it with their own.
They only notice releases that are published and not marked as pre-releases.

Never publish an unsigned disk image. Until signing works, publish the source code only.
