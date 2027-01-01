#!/bin/zsh
# Makes a Flick release: the Mac app, and the Windows programs GitHub built and checked for this commit.
#
#   ./release.sh 1.0.0                build, publish on GitHub, then point both install lines at it
#   ./release.sh 1.0.0 --build-only   build and check into dist/, publish nothing
#   ./release.sh 1.0.0 --new-signer   use this Mac's "Flick Local Signing" key from now on
#
# Every release has to be signed with the same key (mac-signer in latest.txt). With another one macOS sees another app,
# and everybody has to allow Flick again. Keep a copy of the key somewhere safe.
set -eu
cd "${0:A:h}"
fail() { print -u2 "release: $*"; exit 1 }
version=${1:-}; [[ $version =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || fail "give a version, such as ./release.sh 1.0.0"
shift; publish=1; adopt=0
for option in "$@"; do
  case $option in --build-only) publish=0 ;; --new-signer) adopt=1 ;; *) fail "unknown option $option" ;; esac
done
if ((publish)); then
  [[ $(git branch --show-current) == main && -z $(git status --porcelain -uno) ]] || fail "release from a clean main branch"
  git fetch -q origin main; [[ $(git rev-parse HEAD) == $(git rev-parse origin/main) ]] || fail "push main first, so GitHub checks this commit"
  # Every Python file here goes into the app, so one that only this Mac has would be given to everybody.
  loose=$(git ls-files --others -- ":(glob)*.py"); [[ -z $loose ]] || fail "these files aren’t in the repository, so they can’t go into a release: ${loose//$'\n'/, }"
  gh release view "v$version" >/dev/null 2>&1 && fail "v$version is already out"
fi

# The key: in your keychain, or in the one install.sh --source made.
own=${FLICK_KEYCHAIN:-$HOME/.flick/signing/flick.keychain-db}
if ! security find-identity -p codesigning | grep -q '"Flick Local Signing"' && [[ -f $own ]]; then
  security unlock-keychain -p "$(<${own:h}/password)" "$own"; export FLICK_KEYCHAIN=$own
fi
here=$(security find-identity -p codesigning ${FLICK_KEYCHAIN:-} | awk '/"Flick Local Signing"/{print tolower($2)}' | sort -u)
signer=$(awk '$1=="mac-signer"{print $2}' latest.txt)
if ((adopt)); then
  [[ -n $here && $here != *$'\n'* ]] || fail "this Mac needs exactly one \"Flick Local Signing\" key. ./install.sh --source makes one"
  signer=$here
fi
[[ -n $signer && $'\n'$here$'\n' == *$'\n'$signer$'\n'* ]] || fail "this Mac doesn’t have the key Flick is signed with ($signer).
Run this on the Mac that has it, or export \"Flick Local Signing\" from Keychain Access there and open it here.
If it is lost, add --new-signer. Everyone who updates then has to allow Flick once more; the guide shows them how."

app=dist/Flick.app zip=dist/Flick-Mac-arm64.zip
mkdir -p dist; rm -rf dist/Flick.app dist/Flick-Mac-arm64.zip
FLICK_VERSION=$version FLICK_SIGN=${signer:u} FLICK_DEST=$PWD/$app ./build.sh
codesign --verify --deep --strict $app
codesign --verify -R="identifier \"local.srihari.Flick\" and certificate leaf = H\"$signer\"" $app || fail "the app isn’t signed with that key"
[[ $($app/Contents/MacOS/Flick --version) == "Flick $version" ]] || fail "the app doesn’t start"
for tool in MacOS/Flick Resources/cu Resources/cu3 Resources/flick-agent; do
  [[ $(vtool -show-build $app/Contents/$tool | awk '/minos/{print $2}') == 26.0 ]] || fail "$tool isn’t built for macOS 26.0"
done
ditto -c -k --norsrc --keepParent $app $zip
sum=$(shasum -a 256 $zip | cut -d' ' -f1)

rows() { # everything that isn't replaced, then the new rows
  new=$1 awk 'BEGIN{n=split(ENVIRON["new"],l,"\n");for(i=1;i<=n;i++){split(l[i],w," ");put[w[1]]=1}} !($1 in put)' latest.txt; print -r -- "$1"
}
mac="mac-signer $signer
mac-arm64 $version v$version $sum Flick-Mac-arm64.zip"
if ((!publish)); then
  rows "$mac" >dist/latest.txt
  print "Built $zip. dist/latest.txt names it. Nothing was published."; exit 0
fi

# The Windows programs are the ones GitHub drove on real Windows, for this very commit.
run=$(gh run list -w Windows --commit "$(git rev-parse HEAD)" --status success --limit 1 --json databaseId --jq '.[0].databaseId // empty')
files=($zip) new=$mac
if [[ -n $run ]]; then
  windows=$(awk -F'"' '/^version/{print $2; exit}' Windows/Cargo.toml)
  for arch in x64 arm64; do
    exe=dist/Flick-Windows-$arch.exe; rm -f $exe $exe.sha256
    gh run download $run -n Flick-Windows-$arch -D dist
    files+=($exe $exe.sha256); new+="
windows-$arch $windows v$version $(shasum -a 256 $exe | cut -d' ' -f1) Flick-Windows-$arch.exe"
  done
else
  print "No finished Windows check for this commit, so the Windows line keeps the version it has.
To include Windows, stop here, run \"gh workflow run Windows\", wait for it to pass and start again."
  read -q "?Go on with only the Mac? (y/n) " || { print; exit 1 }; print
fi
gh release create "v$version" $files --title "Flick $version" --notes "Install or update with the line in the README."
# Last, so the install lines never name something that isn't there yet.
rows "$new" >dist/latest.txt; cp dist/latest.txt latest.txt
# The Windows download for people who would rather not paste a line.
[[ $new != *windows-x64* ]] || sed -i '' -E "s#releases/download/[^/]+/Flick-Windows-x64.exe#releases/download/v$version/Flick-Windows-x64.exe#" Windows/README.md
git commit -qm "Release Flick $version" latest.txt Windows/README.md; git push -q origin main
print "Flick $version is out. Both install lines fetch it now."
