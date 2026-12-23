#!/bin/sh
# Tests for tools/publish.sh: stub `aws` and `curl` log their arguments. Needs jq.
#   sh tools/test-publish.sh
set -eu
tools=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
export LOG="$t/aws.log" BODIES="$t/bodies"
mkdir -p "$t/bin" "$t/out/pkgs" "$t/out/paid"

# head-object succeeds with EXISTS=1, or for the bucket named in IN
cat >"$t/bin/aws" <<'EOF'
#!/bin/sh
echo "$*" >>"$LOG"
[ "$1" != s3api ] && exit 0
[ "${EXISTS-}" = 1 ] && exit 0
case " $* " in *" --bucket ${IN:-none} "*) exit 0 ;; esac
exit 1
EOF
cat >"$t/bin/curl" <<'EOF'
#!/bin/sh
while [ $# -gt 0 ]; do
    case $1 in --data) echo "$2" >>"$BODIES"; shift ;; esac
    shift
done
printf %s "${CODE:-201}"
EOF
chmod +x "$t/bin/aws" "$t/bin/curl"
PATH=$t/bin:$PATH

cat >"$t/out/catalog.json" <<'EOF'
{"packages": [
 {"name": "free", "version": "1.0.0", "url": "pkgs/free-1.0.0.rvp", "source": "https://github.com/o/free"},
 {"name": "look", "version": "2.0.0", "url": "paid/look-2.0.0.rvp", "paid": true, "provides": "home", "owns": ["www/a.js"]}
]}
EOF
touch "$t/out/keys.json" "$t/out/keys.json.minisig" "$t/out/pkgs/free-1.0.0.rvp" "$t/out/paid/look-2.0.0.rvp"

publish() { # R2_BUCKET_PAID, EXISTS, IN and CODE come from the caller
    : >"$LOG"; : >"$BODIES"
    API=http://api CI_TOKEN=x DL_BASE=https://dl R2_BUCKET=pub R2_ENDPOINT=http://r2 \
        sh "$tools/publish.sh" "$t/out" >"$t/log" 2>&1
}
body() { jq -se --arg n "$1" "any(.[]; .name == \$n and ($2))" "$BODIES" >/dev/null; }
# every aws call that names the paid package goes to the private bucket
private() { grep -q look "$LOG" && ! grep look "$LOG" | grep -Eq 's3://pub/|--bucket pub '; }
no_upload() { ! grep -q 'rvp s3://' "$LOG"; }
refused() { ! publish && grep -q R2_BUCKET_PAID "$t/log" && [ ! -s "$LOG" ]; }

published_free() { ! publish && grep -q 'bump the version' "$t/log"; }
same_bucket() { ! publish && grep -q 'must differ' "$t/log" && [ ! -s "$LOG" ]; }

fail=0
check() { # check <name> <command...>
    n=$1; shift
    if "$@"; then echo "ok   $n"; else echo "FAIL $n"; sed 's/^/     /' "$t/log" "$LOG" "$BODIES"; fail=1; fi
}

export R2_BUCKET_PAID=priv
check "publish" publish
check "paid: private bucket only" private
check "paid: uploaded" grep -q 'paid/look-2.0.0.rvp s3://priv/pkgs/look/2.0.0.rvp' "$LOG"
check "free: public bucket" grep -q 'pkgs/free-1.0.0.rvp s3://pub/pkgs/free/1.0.0.rvp' "$LOG"
check "paid body" body look '.url == "paid:pkgs/look/2.0.0.rvp" and .paid == true and .provides == "home"
    and .owns == ["www/a.js"] and (has("source") | not)'
check "free body" body free '.url == "https://dl/pkgs/free/1.0.0.rvp" and (has("paid") | not) and .provides == ""
    and .owns == [] and .source == "https://github.com/o/free"'

export EXISTS=1
check "re-run" publish
check "re-run: private bucket only" private
check "re-run: no package re-uploaded" no_upload
unset EXISTS

export CODE=409
check "409 on every entry, not in the public bucket" publish
export IN=pub
check "409: paid version already published free is refused" published_free
unset CODE IN

export R2_BUCKET_PAID=pub
check "paid bucket equal to the public one is refused before any upload" same_bucket

unset R2_BUCKET_PAID
check "paid without R2_BUCKET_PAID fails before any upload" refused

jq 'del(.packages[1])' "$t/out/catalog.json" >"$t/free.json"
cp "$t/free.json" "$t/out/catalog.json"
check "free only needs no R2_BUCKET_PAID" publish

exit $fail
