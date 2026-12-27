#!/bin/zsh
# "Flick Cua": Flick with Cua Driver beneath it, living beside the ordinary Flick with its own name, ID, data and permissions.
set -eu
cd "${0:A:h}"
export FLICK_CUA_BUILD=${FLICK_CUA_BUILD:-"/Volumes/1tb Drive SSD/Flick Cua Build"}
FLICK_DEST="$FLICK_CUA_BUILD/Flick Cua.app" FLICK_ID=local.srihari.FlickCua FLICK_NAME="Flick Cua" zsh build.sh
print "Built: $FLICK_CUA_BUILD/Flick Cua.app"
