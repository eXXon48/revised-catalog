#!/bin/sh
# End-to-end tests for tools/build.sh: a stub `gh` serves fixture releases, keys are throwaway.
# Needs jq, minisign, tar, and RVP_BIN with rvp-pack + rvp-verify built from cmu-re-store.
#   RVP_BIN=<dir> sh tools/test-build.sh
# With podman, from a cmu-re-store checkout (<catalog> = absolute path of this repo):
#   ./t.sh cargo build --release --bin rvp-pack --bin rvp-verify
#   MSYS_NO_PATHCONV=1 podman run --rm -v <catalog>:/cat:ro -v rvp-target:/target \
#     -e RVP_BIN=/target/release rvp-build sh /cat/tools/test-build.sh
set -eu
: "${RVP_BIN:?}"
tools=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
export REL="$t/rel"
mkdir -p "$t/bin" "$t/repo/tools"
cp "$tools"/*.sh "$t/repo/tools/"

# gh release download <tag> -R <owner/repo> -p <pattern> -D <dir>; every other call fails (empty notes)
cat >"$t/bin/gh" <<'EOF'
#!/bin/sh
[ "$1 $2" = "release download" ] || exit 1
cp "$REL/${5#*/}/$(printf %s "$3" | tr / _)"/$7 "$9"
EOF
chmod +x "$t/bin/gh"
PATH=$t/bin:$PATH

release() { # release <repo name> <tag> <package>...
    d=$REL/$1/$(printf %s "$2" | tr / _); v=${2#dev/}; v=${v#v}; shift 2
    mkdir -p "$d"
    for p; do
        src=$t/src; rm -rf "$src"; mkdir -p "$src/payload"
        echo "$p $v" >"$src/payload/app.js"
        jq -n --arg n "$p" --arg v "$v" '{formatVersion: 1, name: $n, version: $v, author: "test",
            targetCMU: "74.00.324A", category: "test", description: "fixture", minDaemon: "1.0.0",
            depends: "", conflicts: "", files: [{live: "www/app.js", payload: "payload/app.js",
            mode: "0644", owner: "1000:1000", type: "new", apply: "whole-file"}]}' >"$src/manifest.json"
        "$RVP_BIN/rvp-pack" "$src" "$d/$p-$v.rvp" >/dev/null
    done
}

line() { # line <owner/repo@tag[#asset]>: a list line pinned to the fixture's hash
    r=${1%%@*}; tag=${1#*@}; tag=${tag%%#*}; v=${tag#dev/}; v=${v#v}
    case $1 in *'#'*) p=${1#*#} ;; *) p=${r#*/} ;; esac
    sha=$(sha256sum "$REL/${r#*/}/$(printf %s "$tag" | tr / _)/$p-$v.rvp")
    echo "$1 ${sha%% *}"
}

build() { sh "$t/repo/tools/dry-run.sh" "$t/out" >"$t/log" 2>&1; } # DEV_LIST comes from the caller
entries() { jq -r '[.packages[] | "\(.name) \(.version)"] | sort | join(",")' "$t/out/catalog.json"; }

fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; sed 's/^/     /' "$t/log"; fail=1; }
builds() { # builds <name> <want entries>
    if build && [ "$(entries)" = "$2" ]; then ok "$1"; else bad "$1: want [$2]"; fi
}

skin=eXXon48/cmu-re-skin-revised
release cmu-re-thing v1.0.0 cmu-re-thing
release cmu-re-skin-revised v2.0.0 cmu-re-skin-revised cmu-re-skin-revised-blue cmu-re-other
release cmu-re-skin-revised dev/v2.0.1 cmu-re-skin-revised-blue

line eXXon48/cmu-re-thing@v1.0.0 >"$t/repo/catalog.list"
builds "single-asset line" "cmu-re-thing 1.0.0"

{ line "$skin@v2.0.0#cmu-re-skin-revised"; line "$skin@v2.0.0#cmu-re-skin-revised-blue"; } >"$t/repo/catalog.list"
builds "two assets of one release" "cmu-re-skin-revised 2.0.0,cmu-re-skin-revised-blue 2.0.0"

line "$skin@dev/v2.0.1#cmu-re-skin-revised-blue" >"$t/dev.list"
export DEV_LIST="$t/dev.list"
builds "dev.list replaces only its asset" "cmu-re-skin-revised 2.0.0,cmu-re-skin-revised-blue 2.0.1"
unset DEV_LIST

line "$skin@v2.0.0#cmu-re-other" >"$t/repo/catalog.list"
if ! build && grep -q "does not start with repo name" "$t/log"; then ok "foreign asset refused"; else bad "foreign asset refused"; fi

# paid: the flag goes into the signed core (build.sh runs rvp-verify on the result)
mkdir -p "$t/repo/meta"
{ line "$skin@v2.0.0#cmu-re-skin-revised"; line "$skin@v2.0.0#cmu-re-skin-revised-blue"; } >"$t/repo/catalog.list"
echo '{"paid": true, "title": "Blue"}' >"$t/repo/meta/cmu-re-skin-revised-blue.json"
echo '{"paid": false}' >"$t/repo/meta/cmu-re-skin-revised.json"
paid_ok() {
    h=$("$RVP_BIN/rvp-pack" --extract-core "$t/out/paid/cmu-re-skin-revised-blue-2.0.0.rvp" "$t/paid.core") &&
    tar -xzOf "$t/paid.core" manifest.json | jq -e '.paid == true' >/dev/null &&
    [ ! -e "$t/out/pkgs/cmu-re-skin-revised-blue-2.0.0.rvp" ] &&
    jq -e --arg h "$h" '(.packages[] | select(.name == "cmu-re-skin-revised-blue")
            | .paid == true and .core_blake2b == $h and (has("source") | not)
              and .url == "paid/cmu-re-skin-revised-blue-2.0.0.rvp")
        and (.packages[] | select(.name == "cmu-re-skin-revised")
            | (has("paid") | not) and has("source") and .url == "pkgs/cmu-re-skin-revised-2.0.0.rvp")' \
        "$t/out/catalog.json" >/dev/null
}
if build && paid_ok; then ok "paid meta"; else bad "paid meta"; fi

echo '{"paid": "yes"}' >"$t/repo/meta/cmu-re-skin-revised-blue.json"
if ! build && grep -q "booleans" "$t/log"; then ok "non-boolean paid refused"; else bad "non-boolean paid refused"; fi

# a release already marked paid must not be published as a free one
rm "$t/repo/meta/cmu-re-skin-revised-blue.json"
f=$REL/cmu-re-skin-revised/v2.0.0/cmu-re-skin-revised-blue-2.0.0.rvp
"$RVP_BIN/rvp-pack" --extract-core "$f" "$t/free.core" >/dev/null
"$RVP_BIN/rvp-pack" --mark-paid "$t/free.core" "$t/marked.core" >/dev/null
"$RVP_BIN/rvp-pack" --from-core "$t/marked.core" "$f" >/dev/null
line "$skin@v2.0.0#cmu-re-skin-revised-blue" >"$t/repo/catalog.list"
if ! build && grep -q "paid manifest" "$t/log"; then ok "paid manifest without paid meta refused"; else bad "paid manifest without paid meta refused"; fi

exit $fail
