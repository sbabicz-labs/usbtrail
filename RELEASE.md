# Publishing usbtrail

Follow [GitHub’s immutable release guidance](https://docs.github.com/en/code-security/concepts/supply-chain-security/immutable-releases). Start from a tested commit. Stage the files as a draft, compare the uploaded bytes and publish once. A fix to the executable, inventory, media or checksums requires a new version. Never move a release tag or delete an old release to make a correction.

## Prepare and test

1. Update `Release.installed`, the walkthrough and the installer’s release URL and SHA-256. Commit the inputs. Keep the CLI and the agent instructions in sync.
2. Use a clean checkout of the intended commit. Check the Apple signature and expected SHA-256 of the Swift compiler for the build machine. Run the [local release checks](docs/security-review.md#reproduce-the-local-checks) and the CLI smoke checks in [CI](.github/workflows/ci.yml). Use a temporary `XDG_CONFIG_HOME`. Compare a second clean build, including its SBOM.
3. Check the target repository and its immutable release setting. Use a fresh stable tag matching the CLI version. The updater expects a lightweight tag pointing directly at the full commit SHA and a release targeted at that same SHA.

Run these blocks from the repository root in one maintainer shell with GitHub CLI and jq. Stop on any error. These commands are for a **new** version after the build. Use a maintainer account. Keep tokens and capture files out of the staging directory.

```sh
set -euo pipefail
repo=sbabicz-labs/usbtrail
commit=$(git rev-parse --verify HEAD)
tag=$(.build/dist/usbtrail --version --json | jq -er .version)
test -z "$(git status --porcelain)"
test "$(gh api "repos/$repo" --jq .id)" = 1509111497
test "$(gh api "repos/$repo/commits/$commit" --jq .sha)" = "$commit"
test "$(gh api "repos/$repo/immutable-releases" --jq .enabled)" = true
test -z "$(git tag --list "$tag")"
remote_ref=$(git ls-remote "https://github.com/$repo.git" "refs/tags/$tag")
test -z "$remote_ref"
stage=$(mktemp -d)
cp .build/dist/usbtrail docs/usbtrail.gif docs/usbtrail.mp4 "$stage/"
python3 scripts/sbom.py "$tag" > "$stage/usbtrail.cdx.json"
cmp .build/dist/usbtrail.cdx.json "$stage/usbtrail.cdx.json"
(
  cd "$stage"
  shasum -a 256 usbtrail usbtrail.cdx.json usbtrail.gif usbtrail.mp4 > SHA256SUMS
  shasum -a 256 -c SHA256SUMS
  grep -F "$(shasum -a 256 usbtrail | cut -d' ' -f1)" "$OLDPWD/README.md"
)
```

## Review a draft

Prepare the release notes in a separate file. Include the full source commit, the verified install block, update instructions and relevant test limitations. Set `notes` to the path of that file. Release notes can change after publication, so consumers should verify the artifact itself.

```sh
test -s "${notes:?Set notes to the release notes file}"
gh release create "$tag" -R "$repo" --target "$commit" --draft \
  --title "usbtrail $tag" --notes-file "$notes" "$stage"/*
gh release view "$tag" -R "$repo" --json tagName,targetCommitish,isDraft,assets,body
download=$(mktemp -d)
gh release download "$tag" -R "$repo" --dir "$download"
diff -rq "$stage" "$download"
(cd "$download" && shasum -a 256 -c SHA256SUMS)
```

Confirm the tag and commit, draft state, release notes and exactly five assets. The expected files are `usbtrail`, `usbtrail.cdx.json`, `usbtrail.gif`, `usbtrail.mp4` and `SHA256SUMS`. If the upload failed, inspect the existing draft before retrying. Stop if any published release already uses this tag.

## Publish and verify

After reviewing the draft, publish it once. Use [release verification](https://docs.github.com/en/code-security/how-tos/secure-your-supply-chain/secure-your-dependencies/verify-release-integrity) on fresh downloads.

```sh
gh release edit "$tag" -R "$repo" --draft=false --latest
gh api "repos/$repo/releases/tags/$tag" | jq -e --arg commit "$commit" \
  '.immutable and (.draft | not) and (.prerelease | not) and .target_commitish == $commit'
gh api "repos/$repo/git/ref/tags/$tag" | jq -e --arg commit "$commit" \
  '.object.type == "commit" and .object.sha == $commit'
gh release verify "$tag" -R "$repo"
published=$(mktemp -d)
gh release download "$tag" -R "$repo" --dir "$published"
diff -rq "$stage" "$published"
for file in "$published"/*; do
  gh release verify-asset "$tag" "$file" -R "$repo"
done
(cd "$published" && shasum -a 256 -c SHA256SUMS)
```

Test the [pinned installer](README.md#install-the-verified-release) in a temporary home and `usbtrail update` on a disposable copy of the previous release. Verify the installed SHA-256 and confirm the user’s saved port is preserved. Record the full release commit in the README and the results in the security review.
