#!/bin/sh
# Build the signed catalog from catalog.list.
#   tools/build.sh <out_dir>
# Env:
#   RVP_BIN    dir with rvp-pack + rvp-verify
#   SIGN_KEY   release secret key file        SIGN_PUB  release public key file
#   MINISIGN_PW  release key password (piped to minisign; empty = unencrypted key)
#   TRUST_DIR  dir holding keys.json + keys.json.minisig (root-signed)
#   ROOT_PUB   root public key file for the final check (default: trust/root.pub)
#   DEV_LIST   dev build only: file whose lines override catalog.list per repo (dev.list)
#   Needs jq, minisign, tar.
#   GH_TOKEN   for `gh release download` and the change notes (tools/notes.sh)
# Output: <out>/{catalog.json,keys.json,keys.json.minisig,pkgs/*.rvp}; catalog.json is the unsigned
# release list tools/publish.sh registers with the api (units never read it)
# A meta with "paid": true marks the core paid before signing; that package goes to <out>/paid/
# (not pkgs/) so CI can keep it out of workflow artifacts.
# Any failed check aborts (set -e); nothing is half-published because CI only uploads on success.
set -eu
[ $# -eq 1 ] || { echo "usage: $0 <out_dir>" >&2; exit 2; }
out=$1
repo=$(cd "$(dirname "$0")/.." && pwd)
: "${RVP_BIN:?}" "${SIGN_KEY:?}" "${SIGN_PUB:?}" "${TRUST_DIR:?}"
pw=${MINISIGN_PW-}
root_pub=${ROOT_PUB:-$repo/trust/root.pub}
list=$repo/catalog.list
. "$repo/tools/spec.sh"

sign() { # sign <file> <sigfile> <trusted comment>
    printf '%s\n' "$pw" | minisign -S -H -s "$SIGN_KEY" -m "$1" -x "$2" -t "$3" >/dev/null
}

rm -rf "$out"
mkdir -p "$out/pkgs" "$out/paid"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
seq=$(date -u +%s)
allow='["title","subtitle","description","icon","screenshots","permissions","changes","devOnly","beta","paid"]'
: >"$tmp/entries.jsonl"
seen=" "

# dev build: each dev.list line replaces the catalog.list line of the same repo and package, or is added
if [ -n "${DEV_LIST-}" ]; then
    dev_merge "$DEV_LIST" "$list" >"$tmp/list"
    list=$tmp/list
fi

while read -r spec sha rest || [ -n "$spec" ]; do
    case "$spec" in ''|'#'*) continue ;; esac
    [ -z "$rest" ] || { echo "bad catalog.list line: $spec $sha $rest" >&2; exit 1; }
    case "$spec" in */*@*) ;; *) echo "bad spec (want owner/repo@tag[#package]): $spec" >&2; exit 1 ;; esac
    # a dev/v* build embeds the dev root + hosts: never in a prod catalog
    case "$spec" in *@dev/*) [ -n "${DEV_LIST-}" ] || { echo "dev build in a prod list: $spec" >&2; exit 1; } ;; esac
    case "$sha" in
        *[!0-9a-f]*|'') echo "bad sha256 for $spec" >&2; exit 1 ;;
    esac
    [ ${#sha} -eq 64 ] || { echo "bad sha256 length for $spec" >&2; exit 1; }
    gh_repo=$(spec_repo "$spec"); tag=$(spec_tag "$spec"); pkg=$(spec_pkg "$spec")
    tv=${tag#dev/}; tv=${tv#v}
    case $tag in dev/*) tv=${tv%_dev} ;; esac  # dev/v1.2.3_dev is version 1.2.3
    echo "== $spec"

    # 1. download: exactly one .rvp, or with #package the one named <package>-<tag version>.rvp
    dl=$tmp/dl; rm -rf "$dl"; mkdir -p "$dl"
    if [ -n "$pkg" ]; then
        printf '%s\n' "$pkg" | grep -Eqx '[a-z0-9][a-z0-9._-]{0,63}' || { echo "$spec: bad package name $pkg" >&2; exit 1; }
        gh release download "$tag" -R "$gh_repo" -p "$pkg-$tv.rvp" -D "$dl"
    else
        gh release download "$tag" -R "$gh_repo" -p '*.rvp' -D "$dl"
    fi
    set -- "$dl"/*.rvp
    [ $# -eq 1 ] && [ -f "$1" ] || { echo "$spec: want exactly one .rvp asset, got $#" >&2; exit 1; }
    in=$1

    # 2. hash pinned in catalog.list
    printf '%s  %s\n' "$sha" "$in" | sha256sum -c -

    # 3. strip any signature, sign the core, re-wrap, verify
    "$RVP_BIN/rvp-pack" --extract-core "$in" "$tmp/c.core" >"$tmp/c.hash"
    name=$(tar -xzOf "$tmp/c.core" manifest.json | jq -er '.name | strings')
    printf '%s\n' "$name" | grep -Eqx '[a-z0-9][a-z0-9._-]{0,63}' || { echo "$spec: bad package name $name" >&2; exit 1; }
    meta=$repo/meta/$name.json
    paid=
    if [ -f "$meta" ] && jq -e '.paid == true' "$meta" >/dev/null; then
        paid=1
        "$RVP_BIN/rvp-pack" --mark-paid "$tmp/c.core" "$tmp/paid.core" >"$tmp/c.hash"
        mv "$tmp/paid.core" "$tmp/c.core"
    fi
    sign "$tmp/c.core" "$tmp/c.minisig" "revised-approved $now"

    # manifest (compact JSON inside the core) -> base entry; jq builds everything, nothing is hand-assembled
    tar -xzOf "$tmp/c.core" manifest.json >"$tmp/manifest.json"
    ver=$(jq -er '.version | strings' "$tmp/manifest.json")
    # bind the manifest to its release: the name comes from the repo, the version from the tag
    printf '%s\n' "$ver" | grep -Eqx '[0-9A-Za-z][0-9A-Za-z.+~-]{0,63}' || { echo "$spec: bad version $ver" >&2; exit 1; }
    # the cmu-re- prefix (and the short name of a cmu-re-* repo) belongs to the first-party owner only
    base=${gh_repo#*/}
    if [ -n "$pkg" ]; then
        # one release, several packages: each is named after the repo, alone or with a suffix
        [ "$name" = "$pkg" ] || { echo "$spec: manifest name $name is not $pkg" >&2; exit 1; }
        case $pkg in "$base"|"$base"-*) ;; *) echo "$spec: package $pkg does not start with repo name $base" >&2; exit 1 ;; esac
        [ "${gh_repo%%/*}" = eXXon48 ] || case $name in cmu-re-*) echo "$spec: the cmu-re- prefix is reserved" >&2; exit 1 ;; esac
    elif [ "${gh_repo%%/*}" = eXXon48 ]; then
        [ "$name" = "$base" ] || [ "cmu-re-$name" = "$base" ] \
            || { echo "$spec: package $name does not match repo $base (want $base or ${base#cmu-re-})" >&2; exit 1; }
    else
        case $name in cmu-re-*) echo "$spec: the cmu-re- prefix is reserved" >&2; exit 1 ;; esac
        [ "$name" = "$base" ] || { echo "$spec: package $name does not match repo $base" >&2; exit 1; }
    fi
    # fail closed: a paid manifest without the meta flag would be uploaded to the public bucket
    [ -n "$paid" ] || ! jq -e '.paid == true' "$tmp/manifest.json" >/dev/null \
        || { echo "$spec: paid manifest, but $meta has no \"paid\": true" >&2; exit 1; }
    [ "$ver" = "$tv" ] || { echo "$spec: manifest version $ver does not match tag $tag" >&2; exit 1; }
    case "$seen" in *" $name "*) echo "duplicate package $name" >&2; exit 1 ;; esac
    seen="$seen$name "
    dir=pkgs; [ -z "$paid" ] || dir=paid
    rvp=$dir/$name-$ver.rvp
    "$RVP_BIN/rvp-pack" --from-core "$tmp/c.core" "$out/$rvp" --sig "$tmp/c.minisig" >/dev/null
    "$RVP_BIN/rvp-verify" "$out/$rvp" "$SIGN_PUB"

    # entry = manifest fields + url/size/hash, then allowlisted meta/<name>.json overrides
    size=$(wc -c <"$out/$rvp" | tr -d ' ')
    # source = the GitHub repo the release came from: every free package links its code, a paid one does not
    jq -c --arg url "$rvp" --argjson size "$size" --arg h "$(cat "$tmp/c.hash")" --arg src "https://github.com/$gh_repo" '{
        name, version, title: .name, subtitle: (.description // ""), author: (.author // ""),
        category: (.category // ""), targetCMU, depends: (.depends // ""), conflicts: (.conflicts // ""), provides: (.provides // ""),
        url: $url, size: $size, core_blake2b: $h, source: $src,
        owns: ([.files[]? | select(.type=="modify" and (.apply=="whole-file" or .apply=="binary") and (.over | not)) | .live])}
        | if .owns == [] then del(.owns) else . end' "$tmp/manifest.json" >"$tmp/base.json"
    # change notes from git: changes = this version's, history = the older versions' (tools/notes.sh)
    sh "$repo/tools/notes.sh" "$gh_repo" "$tag" >"$tmp/notes.json" || echo '{"changes":[],"history":[]}' >"$tmp/notes.json"
    jq -cs '.[0] + .[1]' "$tmp/base.json" "$tmp/notes.json" >"$tmp/b2" && mv "$tmp/b2" "$tmp/base.json"
    if [ -f "$meta" ]; then
        jq -e --argjson ok "$allow" 'type == "object" and ((keys - $ok) | length == 0)' "$meta" >/dev/null \
            || { echo "$meta: must be a JSON object using only: $allow" >&2; exit 1; }
        jq -e 'all(.title, .subtitle, .description; . == null or type == "string")
            and all(.screenshots, .permissions, .changes; . == null or type == "array")
            and (.icon | . == null or type == "string" or type == "object")
            and all(.devOnly, .beta, .paid; . == null or type == "boolean")
            and ((.devOnly == true and .beta == true) | not)' "$meta" >/dev/null             || { echo "$meta ($name): title/subtitle/description must be strings, screenshots/permissions/changes arrays, icon a string, object or null, devOnly, beta and paid booleans, devOnly and beta not both true" >&2; exit 1; }
        # devOnly, beta and paid only when true (absent = false in the api and the daemon)
        jq -cs '.[0] * (.[1] | if .devOnly == true then . else del(.devOnly) end | if .beta == true then . else del(.beta) end | if .paid == true then . else del(.paid) end)
            | if .paid then del(.source) else . end' "$tmp/base.json" "$meta" >>"$tmp/entries.jsonl"
    else
        cat "$tmp/base.json" >>"$tmp/entries.jsonl"
    fi
done <"$list"

jq -s --argjson seq "$seq" --arg g "$now" '{format: 1, seq: $seq, generated: $g, packages: .}' "$tmp/entries.jsonl" >"$out/catalog.json"
jq -e . "$out/catalog.json" >/dev/null
cp "$TRUST_DIR/keys.json" "$TRUST_DIR/keys.json.minisig" "$out/"

# final checks (fail closed)
minisign -V -p "$root_pub" -m "$out/keys.json" -x "$out/keys.json.minisig" >/dev/null
echo "catalog seq $seq: $(jq ".packages | length" "$out/catalog.json") packages, all signatures verified"
