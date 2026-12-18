#!/bin/sh
# Tests for tools/spec.sh: sh tools/spec_test.sh
set -u
. "$(dirname "$0")/spec.sh"
fail=0
eq() { # eq <name> <got> <want>
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2] want [$3]"; fail=1; fi
}

eq "repo with package"  "$(spec_repo 'o/r@dev/v2.1.0#r-blue')" "o/r"
eq "tag with package"   "$(spec_tag 'o/r@dev/v2.1.0#r-blue')"  "dev/v2.1.0"
eq "package"            "$(spec_pkg 'o/r@dev/v2.1.0#r-blue')"  "r-blue"
eq "no package"         "$(spec_pkg 'o/r@v1')"                  ""
eq "tag without package" "$(spec_tag 'o/r@v1')"                 "v1"
eq "key with package"   "$(spec_key 'o/r@v1#r-blue')"           "o/r#r-blue"
eq "key without package" "$(spec_key 'o/r@v1')"                 "o/r#r"

t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
printf '%s\n' 'o/r@v1#r-blue aaa' 'o/r@v1#r-green bbb' 'o/s@v3 ccc' 'o/r@v1 ddd' >"$t/list"
printf '%s\n' '# dev' 'o/r@dev/v2#r-green eee' 'o/s@dev/v4 fff' >"$t/dev"
eq "dev override" "$(dev_merge "$t/dev" "$t/list" | tr '\n' '|')" \
    "o/r@v1#r-blue aaa|o/r@v1 ddd|# dev|o/r@dev/v2#r-green eee|o/s@dev/v4 fff|"

# a line without #package lists the package named after the repo: the same key as repo#<repo name>
printf '%s\n' 'o/r@v1 aaa' 'o/r@v1#r-blue bbb' >"$t/list"
printf '%s\n' 'o/r@dev/v2#r ccc' >"$t/dev"
eq "dev #repo-name replaces a plain line" "$(dev_merge "$t/dev" "$t/list" | tr '\n' '|')" \
    "o/r@v1#r-blue bbb|o/r@dev/v2#r ccc|"
printf '%s\n' 'o/r@dev/v2 ddd' >"$t/dev"
printf '%s\n' 'o/r@v1#r aaa' >"$t/list"
eq "dev plain line replaces #repo-name" "$(dev_merge "$t/dev" "$t/list" | tr '\n' '|')" "o/r@dev/v2 ddd|"

exit $fail
