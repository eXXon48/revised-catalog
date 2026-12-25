# revised-catalog

Catalog of CMU-Revised packages.

## Submission flow

1. A package repo tag `vN` triggers its CI, which builds an UNSIGNED `.rvp` and publishes it as a GitHub Release (one `.rvp` asset, or several: see below).
2. A PR to this repo adds a `owner/repo@tag[#package] sha256` line to `catalog.list` (the sha256 of that `.rvp`).
3. A same-repo PR (fork PRs are skipped: no secrets) runs a dry-run: `tools/build.sh` with throwaway keys. It downloads each listed release, checks the hash, signs, and verifies the result. The output is uploaded as an artifact; nothing real is signed.
4. Every push to `main` runs the dry-run again. Publishing is manual: Actions → catalog → Run workflow on `main` with `dry_run` unticked. The `release` job (GitHub Environment `release`, owner approval) then does the same with the real release key: it signs every package core, builds `catalog.json`, signs it, and uploads `out/` except `out/paid/` as the workflow artifact. Deploy to cmu-revised.com is not part of this repo yet.

One release can carry several packages (the skin in each accent colour, for example). A line then names the package after the tag: `owner/repo@tag#package sha256`. Only `<package>-<tag version>.rvp` is downloaded, its manifest name must be `<package>`, and `<package>` must be the repo name or start with `<repo name>-`. In `dev.list` such a line overrides the `catalog.list` line with the same repo and package. Tests: `sh tools/spec_test.sh` (line parser), `tools/test-build.sh` (the whole build against fixture releases; the command is at the top of the file) and `sh tools/test-publish.sh` (publishing, with stub `aws` and `curl`).

Every entry gets `source`: the `https://github.com/<repo>` of its `catalog.list` line, so the Store links each package's code.

Change notes come from git (`tools/notes.sh`): the commit subjects between neighbouring tags. A `changes` in meta overrides the current version's.

Optional `meta/<name>.json` (a JSON object) overrides or adds only these entry fields: `title`, `subtitle`, `description`, `icon`, `screenshots`, `permissions`, `changes`, `devOnly` (boolean; true lists the package only in the store's Developer section and installs it only in developer mode), `paid` (boolean; see "Paid packages"), `beta` (boolean; true offers the package only to cars with Beta apps turned on in the Store or on the cmu-revised.com account, and marks it as beta; not together with `devOnly`). Any other key aborts the build.

## Paid packages

`"paid": true` in `meta/<name>.json` makes a package paid. `tools/build.sh` writes `paid: true` into the manifest before signing, so the signature covers the flag, drops `source` from the entry and puts the file in `out/paid/`, which the workflow leaves out of its artifacts. `tools/publish.sh` uploads it only to the private bucket (`R2_BUCKET_PAID`: `revised-pkgs-priv`, dev `revised-pkgs-priv-dev`) and registers it with the url `paid:pkgs/<name>/<version>.rvp`. A published version stays free or paid as it was first published: `tools/publish.sh` stops before any upload when a version is already in the other bucket, and the api refuses a changed flag (`422 paid_changed`). Making a package paid, or free again, takes a new version.

## Dev and prod

`main` is prod (above). `develop` is dev: every push runs `publish-dev` (Environment `dev-release`, no approval), which builds with `dev.list` overriding `catalog.list` per repo, signs with the dev release key endorsed by `trust-dev/`, uploads to the `revised-pkgs-dev` bucket (`https://dl-dev.cmu-revised.com`) and registers with `https://dev-api.cmu-revised.com/v1`. The dev hosts are behind Cloudflare Access: the job sends the service token in the Environment secrets `CF_ACCESS_ID` / `CF_ACCESS_SECRET`. `dev.list` must carry the dev store build (`eXXon48/cmu-re-store@dev/v…_dev`): it embeds the dev root and dev hosts. Changes reach `main` by merging `develop`; `dev.list` and `trust-dev/` are ignored there.

## Keys

Two tiers. The offline ROOT key signs `trust/keys.json`, the list of release keys. The RELEASE key signs every package and `catalog.json`; it exists only as a secret of the `release` Environment. Setup and rotation: [`trust/README.md`](trust/README.md).

## Local dry-run

Needs `minisign`, `jq`, `gh` (logged in), and `rvp-pack` / `rvp-verify` built from cmu-re-store:

    RVP_BIN=/path/to/target/release tools/dry-run.sh /tmp/out

Output: `catalog.json(.minisig)`, `keys.json(.minisig)`, `pkgs/*.rvp` (paid ones in `paid/*.rvp`). Any failed check aborts with a non-zero exit.
