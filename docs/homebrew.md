# Install McClean from source with Homebrew

The [McClean tap](https://github.com/sairajkhope/homebrew-tap) builds the 0.7.0 beta on your Mac. Choose either formula or install both. Use macOS 14 or later with [Homebrew](https://brew.sh/) and current Apple development tools. Homebrew installs Rust as a build dependency. Allow network access for the source archive, pinned build dependencies and locked Cargo packages.

Review the formula you intend to install. Homebrew may ask you to confirm trust in it. On versions with [formula trust controls](https://docs.brew.sh/Manpage), a fully qualified name lets you choose the specific formula.

## Terminal and coding agents

The [CLI formula](https://github.com/sairajkhope/homebrew-tap/blob/main/Formula/mcclean.rb) needs the Xcode Command Line Tools or Xcode. It installs the standalone command, shell completions, license notices and a project-scoped MCP server script. It starts no service or window.

```sh
brew install sairajkhope/tap/mcclean
mcclean --version
mcclean doctor
mcclean smart --all
mcclean clean --developer . --dry-run
```

If a previous manual install takes precedence, check `type -a mcclean` and run `"$(brew --prefix mcclean)/bin/mcclean" --version`. See the [CLI guide](cli.md) for manual installation and removal. Follow [Homebrew's shell setup](https://docs.brew.sh/Shell-Completion) to load completions for Bash, Zsh or Fish.

For the optional [MCP server](mcp.md), use `$(brew --prefix mcclean)/share/mcclean/mcclean_mcp.py` as the script and `$(brew --prefix mcclean)/bin/mcclean` as the executable. Resolve both paths in your shell before entering them in the client configuration. The server requires Python 3.9 or newer.

## Desktop and menu bar

The [desktop formula](https://github.com/sairajkhope/homebrew-tap/blob/main/Formula/mcclean-desktop.rb) requires full Xcode with its command line tools selected. It builds the SwiftUI app, menu and bundled Rust scanner. The app has a local ad hoc signature. Apple has not notarized this beta.

```sh
brew install sairajkhope/tap/mcclean-desktop
open "$(brew --prefix mcclean-desktop)/Lightning McClean.app"
```

If you also installed the CLI, try `mcclean open` after the first launch. The app stays under Homebrew's prefix. Copying it elsewhere creates an independent copy that Homebrew cannot update.

## Upgrade and uninstall

Before upgrading or removing the desktop app, disable any schedules, the file monitor and login jobs you enabled. Quit the app and menu. Their saved jobs can point to an old version in Homebrew's Cellar. Open the updated app from its prefix and re-enable only the jobs you want.

```sh
brew update
# Run the upgrade for each formula you installed.
brew upgrade sairajkhope/tap/mcclean
brew upgrade sairajkhope/tap/mcclean-desktop
```

Restart any MCP client that uses the updated CLI. Updates come through the tap when a maintainer publishes a new recipe. No McClean account or update daemon is needed.

Use `brew uninstall sairajkhope/tap/mcclean` or `brew uninstall sairajkhope/tap/mcclean-desktop` to remove the corresponding installation. Restore any quarantined files you need before removing personal settings or support files.

## Publish a source update

1. Follow the [release checklist](release.md) to prepare a reviewed source ZIP from a clean tagged revision. Use a numeric version and tag such as `0.7.0` and `v0.7.0`.
2. Publish the exact `Lightning-McClean-VERSION-source.zip` produced by `make source` and its `.zip.sha256` receipt on the corresponding GitHub release. Keep the release assets immutable. Avoid GitHub's automatic repository snapshot, which has a different layout and digest.
3. Generate both recipes from those same files. Set `TAP_DIR` to a local checkout of `sairajkhope/homebrew-tap`. From the McClean source checkout, run

```sh
make tap
mkdir -p "${TAP_DIR:?Set TAP_DIR}/Formula"
install -m 644 build/homebrew/Formula/*.rb "$TAP_DIR/Formula/"
```

4. Review the URLs, checksums and build instructions. The generators check local archive layout and receipts. Establish trust in the underlying release separately. `make tap` generates source recipes for both tools. It passes `--source` to the CLI generator. Its other mode is reserved for [signed binary distribution](distribution.md).
5. Run `MCCLEAN_TEST_HOMEBREW=1 python3 tests/test_homebrew.py` and `MCCLEAN_TEST_HOMEBREW=1 python3 tests/test_desktop_tap.py` to load generated fixture recipes into Homebrew offline. On a clean Mac or disposable CI runner, use the proposed tap commit and actual release assets to install and run `brew test` against each fully qualified formula. Confirm the CLI works without the app and check desktop startup separately.
6. Publish the reviewed tap commit. Test an upgrade from the previous version when available. For packaging-only changes at an existing version, see [Homebrew revisions](https://docs.brew.sh/Formula-Cookbook).
