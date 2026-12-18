# publish-extension

This GitHub Action publishes a Locally Extension to the Locally API.

[Locally Extensions](https://locally.build/docs/extensions) are [built using the Locally Extensions SDK](https://github.com/locallybuild/locally-extensions-sdk). These are then released by being published to GitHub Releases (via a `git tag v1.x.x`) and published to the Locally API via this GitHub Action (using OIDC).

> **Note**: Publishing a Locally Extension requires that the repository containing the extension is configured within the Locally backend. At this time that isn't publicly exposed, but we plan to do this in the future, [please reach out if you're interested](https://locally.build/get-in-touch) and we can make that happen.

## Usage

Assuming you release 

```yaml
# .github/workflows/release.yml
name: Release

on:
  push:
    tags: ['v*.*.*']

permissions:
  contents: write # create the release
  id-token: write # submit it to Locally

jobs:
  release:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
      
      - run: make test

      - run: make release VERSION="${GITHUB_REF_NAME}"
      - uses: locallybuild/publish-extension@v1
        with:
          extension: hashicorp-consul
```

The action runs on Linux and macOS runners, and requires `gh`, `jq` and `curl` (which are available in the built-in available in GitHub).

Releasing and submitting happen in the same job on purpose: a release created with the job's `GITHUB_TOKEN` doesn't start other workflows.

### Inputs

| Input | Default | Description |
|-------|---------|-------------|
| `extension` | (required) | The extension's name without its namespace, such as `example`. |
| `namespace` | `locallybuild` | The publisher namespace the extension belongs to. |
| `dist` | `dist` | The directory holding the archives and their `.sha256` files. |
| `tag` | `${{ github.ref_name }}` | The release tag: `v` followed by a semantic version, and the tag the run was started by. |
| `release-notes` | empty | Path to a file holding the release notes. Empty means GitHub's generated notes. |
| `api-url` | `https://api.locally.build` | The Locally API's base URL. It must be `https://`, with no user name, query or fragment. |
| `submit` | `true` | `true` or `false`: whether to submit the release to Locally. |
| `github-token` | `${{ github.token }}` | The token used to create the release. |

### Outputs

| Output | Description |
|--------|-------------|
| `release-url` | The GitHub release's URL. |
| `submission-uuid` | The Locally submission's UUID, or empty when the release wasn't submitted. |

### Permissions

The job needs:

- `contents: write`, to create the release and upload the archives.
- `id-token: write`, to submit to Locally. The action asks GitHub for an OIDC token made for `<api-url>/extensions/publish`, and Locally checks it against the publisher trust. Without this permission the action fails before it creates the release, unless `submit` is `false`.

## What the action expects

The workflow must run from a push of a tag that looks like `v1.2.3` (a `v` followed by a [semantic version](https://semver.org), so `v1.2.3-rc.1` is fine too).

The dist directory (`dist` by default) must contain only these files, for at least one platform:

```text
locally-extension-<name>-<os>-<arch>-v<version>.tar.gz
locally-extension-<name>-<os>-<arch>-v<version>.tar.gz.sha256
```

- `<name>` is the extension's name without its namespace, for example `example`.
- `<os>` is `darwin`, `linux` or `windows`, and `<arch>` is `amd64` or `arm64`.
- `<version>` is the tag without its leading `v`.
- Each archive holds exactly one entry: a regular file called `locally-extension-<name>`, or `locally-extension-<name>.exe` for Windows, at the top level.
- Each `.sha256` file is the SHA-256 of that binary (not of the archive) in the format `sha256sum` writes: `<hex>  locally-extension-<name>`.
- Archives can be up to 200 MiB, and the binary inside up to 512 MiB.

Anything else in the directory, such as a `checksums.txt` or a `.DS_Store`, fails the check, because every file in it is attached to the release.

We recommend building for:

* `darwin/amd64`
* `darwin/arm64`
* `linux/amd64`
* `linux/arm64`
* `windows/amd64`
* `windows/arm64`

## How it works

Each step is a bash script in `scripts/`, run in this order:

| Script | What it does |
|--------|--------------|
| `check-inputs.sh` | Checks the extension name and namespace, the API URL, that the tag looks like `v1.2.3` and that the run was started by a push of that tag. |
| `check-dist.sh` | Checks every file in the dist directory against the rules above, then writes the list of targets for the later steps and adds a table of them to the job summary. |
| `metadata.sh` | Runs the runner's own binary with `metadata`, checks it names the extension and the tag's version, writes it to `metadata.json` in the dist directory, and adds what it requires and its licence agreements to the job summary. |
| `submit.sh check` | Works out whether to submit, and fails if the job can't get an OIDC token. This runs before the release is created, so a run that can't submit doesn't leave a release behind. |
| `create-release.sh` | Creates the release for the tag (a pre-release if the version has a pre-release part, such as `-rc.1`) and uploads every archive and `.sha256` file, and `metadata.json`. |
| `submit.sh send` | Gets the OIDC token, masks it, and posts the extension and tag to `<api-url>/v1/extensions/publish`. If Locally refuses, the error explains the code and what to do about it (the explanations are in `scripts/errors.sh`). |

The scripts read their inputs from `INPUT_*` environment variables, report problems as `::error::` annotations, and report every problem they find before failing, so one run tells you everything that needs fixing.

### Re-running

If the release for the tag already exists, for example because the workflow is re-run after the submission failed, the action checks it holds exactly the files in the dist directory with the same contents. GitHub's recorded SHA-256 for each asset is used where there is one; otherwise the asset is downloaded and hashed. If everything matches, nothing is uploaded and the action goes on to submit. If anything is missing, extra or different, the action fails and leaves the release as it is. It never replaces or deletes a release asset: once Locally has recorded a checksum for an archive, changing it would break installs. Release a new version instead.

So a re-run only succeeds if your build is reproducible: building the same commit again must give byte-identical archives. Take timestamps from the commit rather than the clock (for example `git log -1 --format=%ct`), and write the archives with fixed metadata, such as GNU tar's `--sort=name --mtime=@<epoch> --owner=0 --group=0 --numeric-owner` piped through `gzip -n`. Go builds with `-trimpath -buildvcs=false` and fixed `-ldflags` are reproducible.

Submitting the same version twice fails too (`version_exists` or `submission_in_progress`), so a re-run after a successful submission isn't silently green.

## Development

The tests use [bats-core](https://github.com/bats-core/bats-core) and build their fixture archives as they run. `gh` and `curl` are replaced by the stand-ins in `tests/fakes/`, so the tests make no network calls. On macOS:

```bash
brew install bats-core shellcheck
bats tests/
shellcheck -x scripts/*.sh tests/fakes/*
```

The scripts run on GitHub's Ubuntu runners (GNU tar and coreutils) and on macOS (BSD tar, and the system bash 3.2), so stick to portable commands: `wc -c` rather than `stat` for file sizes, and the `sha256_hex` helper in `scripts/lib.sh` rather than `sha256sum` directly.

`PUBLISH_EXTENSION_MAX_ARCHIVE_BYTES` and `PUBLISH_EXTENSION_MAX_BINARY_BYTES` lower the size limits so the tests don't need large files. `PUBLISH_EXTENSION_TEST_REF` stands in for `GITHUB_REF`, because the end-to-end job runs from `workflow_dispatch` and GitHub doesn't let a workflow change `GITHUB_REF`. The action only accepts it with `submit: false`, and prints a warning when it does. All three are for this repository's tests only; don't set them in a workflow.

The `Test` workflow runs shellcheck and bats on every push and pull request. Run it by hand (`gh workflow run test.yml --ref main`) to also run the end-to-end job: it builds two fixture archives, pushes a throwaway `v0.0.0-e2e.<run id>` tag, runs the action with `submit: false`, checks the release, rebuilds them and checks a re-run with the identical files passes and one with a changed archive fails without touching the release, then deletes the release and the tag.

## Releasing the action

Update `CHANGELOG.md`, then tag the commit and move the major version tag:

```bash
git tag -a v1.0.1 -m v1.0.1
git tag -fa v1 -m v1.0.1
git push origin v1.0.1
git push -f origin v1
```

## Licence

Apache 2.0, see [LICENSE](LICENSE).
