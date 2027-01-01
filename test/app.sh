# Sourced by the tests that run inside the app. Builds the app around a test, compiling only what changed since that test
# was last built in this folder: a fresh build takes about 20 seconds, one after a small edit two or three.
#
#   work=$(mktemp -d); app_test NAME TEST.swift EXECUTABLE [swiftc options]
#
# The app's own settings and memory are never touched: a build only knows the folder and the defaults it is given when it
# runs, in FLICK_TEST_WORK and FLICK_TEST_SUITE, and stops at once without them. Set before calling:
#   offline=1        the app never starts the bridge
#   voice_edit=...   a sed script for Voice.swift
source runtime/flags.sh
zmodload zsh/system
app_test() {
  local name=$1 main=$2 out=$3 dir=$PWD/dist/tests/$1 f edit lock; shift 3
  export FLICK_TEST_WORK=${FLICK_TEST_WORK:-$work} FLICK_TEST_SUITE=${FLICK_TEST_SUITE:-Flick-$name-$$}
  mkdir -p "$dir"; : >>"$dir/lock"; zsystem flock -f lock "$dir/lock"
  local home='s|FileManager.default.homeDirectoryForCurrentUser|URL(fileURLWithPath:ProcessInfo.processInfo.environment["FLICK_TEST_WORK"]!)|g'
  local sources=("$main" ThirdParty/Freefall/*.swift)
  for f in *.swift; do
    edit=
    case $f in
      Foreground.swift|Hands.swift|Icon.swift|Mend.swift) continue ;; # programs of their own
      Flick.swift)
        edit='/^@main struct FlickApp/,$d;s/UserDefaults.standard/UserDefaults(suiteName:ProcessInfo.processInfo.environment["FLICK_TEST_SUITE"]!)!/'
        [[ -z ${offline:-} ]] || edit+=';s/guard connect else{return}/guard connect \&\& false else{return}/' ;;
      Voice.swift) edit=${voice_edit:-} ;;
    esac
    # Every file, not only the memory: setup, the notch and the record of what is allowed keep things in the home folder too.
    if grep -q homeDirectoryForCurrentUser "$f"; then edit+="${edit:+;}$home"; fi
    if [[ -z $edit ]]; then sources+=("$f"); continue; fi
    sed "$edit" "$f" >"$dir/new"
    # Left alone when it is the same, so it isn't compiled again.
    cmp -s "$dir/new" "$dir/$f" || mv "$dir/new" "$dir/$f"
    sources+=("$dir/$f")
  done
  # Where the compiler keeps what it can use again.
  { print -r -- "{\"\":{\"swift-dependencies\":\"$dir/all.swiftdeps\"}"
    for f in $sources; do print -r -- ",\"$f\":{\"object\":\"$dir/${f:t:r}.o\",\"swift-dependencies\":\"$dir/${f:t:r}.swiftdeps\"}"; done
    print -r -- "}"; } >"$dir/map.json"
  # It doesn't look at the speech library, so a new one links again.
  for f in ${(M)flags:#*.a}; do [[ $dir/built -nt $f ]] || rm -f "$dir/built"; done
  swiftc -incremental -enable-batch-mode -module-name FlickTest -output-file-map "$dir/map.json" -j 3 -swift-version 5 \
    -target arm64-apple-macos${FLICK_MACOS:-26.0} "$@" $sources "${flags[@]}" -o "$dir/built" || { rm -f "$dir/built"; return 1; }
  cp -c "$dir/built" "$out" 2>/dev/null || cp "$dir/built" "$out"
  zsystem flock -u $lock
}
