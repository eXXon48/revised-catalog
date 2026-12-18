# Parse a catalog.list spec: owner/repo@tag[#package]. Sourced by tools/build.sh.
# Without #package the release holds exactly one .rvp; with it, one release can carry several
# packages and the line names the one it lists.
spec_repo() { s=${1%%#*}; printf '%s\n' "${s%%@*}"; }
spec_tag()  { s=${1%%#*}; printf '%s\n' "${s#*@}"; }
spec_pkg()  { case $1 in *'#'*) printf '%s\n' "${1#*#}" ;; *) echo ;; esac; }
# the key a dev.list line overrides: owner/repo#package; a line without #package lists the
# package named after the repo, so it has the same key as owner/repo#<repo name>
spec_key()  { r=$(spec_repo "$1"); p=$(spec_pkg "$1"); printf '%s#%s\n' "$r" "${p:-${r#*/}}"; }

# dev_merge <dev.list> <catalog.list>: catalog lines whose key no dev line has, then the dev lines
dev_merge() {
    awk 'function key(s,   p, r) {
             p = ""; if (index(s, "#")) p = substr(s, index(s, "#") + 1)
             sub(/[@#].*/, "", s); r = s; sub(/.*\//, "", r)
             return s "#" (p == "" ? r : p)
         }
         FNR == NR { if (NF && $1 !~ /^#/) dev[key($1)] = 1; next }
         { if (!(key($1) in dev)) print }' "$1" "$2"
    cat "$1"
}
