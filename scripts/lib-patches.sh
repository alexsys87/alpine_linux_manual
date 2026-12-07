# Shared by build-kernel-antminer-s9.sh and build-uboot-antminer-s9.sh
# (sourced, POSIX sh): patches and config fragments for a source tree.

# resolve_dirs VAR "dir1 dir2": absolute paths of existing directories
# (no spaces in the paths), checked before the build script changes directory.
resolve_dirs() {
    _var=$1; _res=
    for _d in $2; do
        [ -d "$_d" ] || { echo "$_var: no directory $_d" >&2; exit 1; }
        _res="$_res $(cd "$_d" && pwd -P)"
    done
    echo "$_res"
}

# resolve_files VAR "file1 file2": absolute paths of existing files.
resolve_files() {
    _var=$1; _res=
    for _f in $2; do
        [ -f "$_f" ] || { echo "$_var: no file $_f" >&2; exit 1; }
        _res="$_res $(cd "$(dirname "$_f")" && pwd -P)/$(basename "$_f")"
    done
    echo "$_res"
}

# reset_tree: back to the cloned tag, so the tree is always the tag plus the
# current patches. A patch removed or changed since an earlier run does not
# stay behind. Build outputs are ignored by git and are kept (incremental
# builds); manual edits in the tree are lost.
reset_tree() {
    git checkout -q -- .
    git clean -q -fd
}

# apply_patch_dirs DIR...: every *.patch of each directory, in name
# order, directory by directory, with git apply (git diff / git format-patch
# output, paths from the top of the tree).
apply_patch_dirs() {
    for _d in "$@"; do
        for _p in "$_d"/*.patch; do
            [ -e "$_p" ] || continue
            git apply "$_p" || {
                echo "Cannot apply $_p (made for another version of the tree?)" >&2
                echo "To see the failed hunks: cd $(pwd) && git apply --reject $_p (the next run resets the tree)" >&2
                exit 1
            }
            echo ">>> Applied: $_p"
        done
    done
}

# check_config_fragments FILE...: merge_config.sh -m does not fail on
# options that olddefconfig drops (a missing dependency, a typo), so check
# that every "CONFIG_X=..." line made it into .config and that no
# "# CONFIG_X is not set" option is set. When several fragments set an option,
# the last one wins, as in merge_config.sh.
check_config_fragments() {
    _bad=$(awk '
        /^CONFIG_[A-Za-z0-9_]+=/ { n = $0; sub(/=.*/, "", n); want[n] = $0; src[n] = FILENAME; next }
        /^# CONFIG_[A-Za-z0-9_]+ is not set$/ { n = $2; want[n] = "unset"; src[n] = FILENAME; next }
        END {
            while ((getline line < ".config") > 0) {
                if (line ~ /^CONFIG_/) { n = line; sub(/=.*/, "", n); have[n] = line }
            }
            for (n in want) {
                if (want[n] == "unset") { if (n in have) print "# " n " is not set (" src[n] ")" }
                else if (have[n] != want[n]) print want[n] " (" src[n] ")"
            }
        }' "$@")
    [ -z "$_bad" ] || { echo "Options not applied (olddefconfig dropped them):" >&2; echo "$_bad" >&2; exit 1; }
}
