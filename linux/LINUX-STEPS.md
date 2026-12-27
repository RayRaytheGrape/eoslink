# Building EOS Link on Debian 13 (trixie)

Unzip, then in a terminal inside the `ios-app` folder:

1. `bash linux/setup-debian.sh` (about 15 minutes; asks for your Linux password).
   If swiftly says it doesn't recognise Debian 13, choose Debian 12.
2. Open a new terminal. `swift --version` should say 6.4.
3. In a browser, download **Xcode 27.1** (`Xcode.xip`, several GB) from
   https://developer.apple.com/download/all/?q=Xcode . Apple asks you to sign in with
   your existing Apple ID and accept the licence. No paid membership.
4. `xtool setup`: choose `1: Password` and type your Apple ID and password yourself.
   Then give the path, e.g. `~/Downloads/Xcode_27.1.xip`. Check: `swift sdk list` shows `darwin`.
5. `bash linux/build.sh`: makes the `.ipa`. Send `build-log.txt` if it fails.
6. To put it on the iPhone: plug the iPhone in by USB, tap Trust on it, then
   `xtool dev` (builds, signs with your Apple ID, installs).
   On the iPhone: Settings > Privacy & Security > Developer Mode, on, restart.
   Free Apple ID apps stop opening after 7 days; run `xtool dev` again to renew.

Space: allow about 30 GB free (Swift, Xcode.xip, and the extracted iOS SDK).

## Optional: build on GitHub too (private repo, your existing account)

`bash linux/github-setup.sh` installs the GitHub CLI if needed, asks you to sign in
in the browser, creates a private repo `eoslink`, pushes, waits for the build and
downloads `EOSLink-unsigned.ipa` plus `build-log.txt` into `ci-output/`.
Each later `git push` builds again. The GitHub build uses Mac build minutes, which
count faster than Linux minutes on a private repo; see GitHub > Settings > Billing.
The GitHub IPA is unsigned: it shows the code compiles, but installing still goes
through `xtool dev` on this laptop.
