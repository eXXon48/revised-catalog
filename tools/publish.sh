#!/bin/sh
# Publish a built catalog (tools/build.sh <out>): upload the signed packages + keys to the dl
# bucket (Cloudflare R2, S3 API), then register each release with the api (POST ci/releases).
#   tools/publish.sh <out_dir>
# Env:
#   API        api base, e.g. https://api.cmu-revised.com/v1      CI_TOKEN  api CI bearer token
#   DL_BASE    public base of the bucket, e.g. https://dl.cmu-revised.com (the api refuses urls outside it)
#   R2_BUCKET_PAID  private bucket for paid packages (required only when the catalog has one)
#   CF_ACCESS_ID, CF_ACCESS_SECRET  Cloudflare Access service token, when the api is behind Access (dev)
#   R2_BUCKET, R2_ENDPOINT, AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY   for `aws s3 cp`
#   NO_UPLOAD=1  skip the upload (register only: local api test)
#   Needs jq, curl, aws (unless NO_UPLOAD).
# An already registered name@version (409) is skipped: re-running after a partial publish is safe.
# A published name@version is immutable: a package object already in the bucket is never overwritten, and it
# stays free or paid as first published (the api refuses a changed flag with 422 paid_changed). Turning a
# package paid or free takes a new version; a catalog that does not have one is refused before any upload.
set -eu
[ $# -eq 1 ] || { echo "usage: $0 <out_dir>" >&2; exit 2; }
out=$1
: "${API:?}" "${CI_TOKEN:?}" "${DL_BASE:?}"
dl=${DL_BASE%/}
# extra curl arguments for the api
set --
if [ -n "${CF_ACCESS_ID-}" ]; then
    set -- -H "cf-access-client-id: $CF_ACCESS_ID" -H "cf-access-client-secret: ${CF_ACCESS_SECRET:?}"
fi

up() { # up <file> <key> <bucket>
    [ "${NO_UPLOAD-}" = 1 ] && return 0
    aws s3 cp --only-show-errors --endpoint-url "$R2_ENDPOINT" "$1" "s3://${3:?}/$2"
}
exists() { # exists <key> <bucket>: the object is already in the bucket
    [ "${NO_UPLOAD-}" = 1 ] && return 1
    aws s3api head-object --endpoint-url "$R2_ENDPOINT" --bucket "$2" --key "$1" >/dev/null 2>&1
}

# before any upload: a paid package must never fall back to the public bucket
if [ "${NO_UPLOAD-}" != 1 ] && jq -e 'any(.packages[]; .paid == true)' "$out/catalog.json" >/dev/null; then
    : "${R2_BUCKET_PAID:?}"
    [ "$R2_BUCKET_PAID" != "${R2_BUCKET-}" ] || { echo "R2_BUCKET_PAID must differ from R2_BUCKET" >&2; exit 1; }
fi

# before any upload: a version already in the other bucket was published with the other paid flag
flipped=$(jq -r '.packages[] | "\(.name) \(.version) \(.paid == true)"' "$out/catalog.json" | while read -r name ver paid; do
    if [ "$paid" = true ]; then other=${R2_BUCKET-} was=free; else other=${R2_BUCKET_PAID-} was=paid; fi
    if [ -n "$other" ] && exists "pkgs/$name/$ver.rvp" "$other"; then
        echo "$name $ver: already published $was (in bucket $other); bump the version"
    fi
done)
[ -z "$flipped" ] || { echo "$flipped" >&2; exit 1; }

# keys first: a daemon that sees a new release must already find the keys that signed it
up "$out/keys.json" keys.json "${R2_BUCKET-}"
up "$out/keys.json.minisig" keys.json.minisig "${R2_BUCKET-}"

resp=$(mktemp)
trap 'rm -f "$resp"' EXIT
jq -c '.packages[]' "$out/catalog.json" | while read -r e; do
    name=$(printf '%s' "$e" | jq -r .name)
    ver=$(printf '%s' "$e" | jq -r .version)
    key=pkgs/$name/$ver.rvp
    paid=$(printf '%s' "$e" | jq -r .paid)
    if [ "$paid" = true ]; then
        bucket=${R2_BUCKET_PAID-} url=paid:$key
    else
        bucket=${R2_BUCKET-} url=$dl/$key
    fi
    if exists "$key" "$bucket"; then
        echo "kept $key (already published)"
    else
        up "$out/$(printf '%s' "$e" | jq -r .url)" "$key" "$bucket"
    fi
    # ponytail: icon / screenshots not sent (no meta uses them yet); upload + prefix DL_BASE when one does
    body=$(printf '%s' "$e" | jq -c --arg u "$url" '{name, version, url: $u, size, core_blake2b, depends, conflicts, provides: (.provides // ""), owns: (.owns // []),
        targetCMU, devOnly: (.devOnly // false), beta: (.beta // false), title, subtitle, category, author,
        description: (.description // ""), permissions: (.permissions // []), changes: (.changes // []), history: (.history // [])} + (if .source then {source} else {} end) + (if .paid then {paid} else {} end)')
    code=$(curl -sS -o "$resp" -w '%{http_code}' -X POST "$@" -H "authorization: Bearer $CI_TOKEN" \
        -H 'content-type: application/json' --data "$body" "$API/ci/releases")
    case $code in
        201) echo "registered $name $ver" ;;
        409) echo "exists $name $ver" ;;
        *) echo "$name $ver: http $code $(cat "$resp")" >&2; exit 1 ;;
    esac
done
