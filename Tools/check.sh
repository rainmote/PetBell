#!/bin/bash
# Reproducible checks. The optional integration pass uses a temporary T3 home
# and Orca's offline plugin harness. It does not launch a user task or approve code.
set -euo pipefail
cd "$(dirname "$0")/.."
export PETBELL_BUILD="${PETBELL_BUILD:-$PWD/.build}"
mode="${1:---offline}"
[[ "$mode" == --offline || "$mode" == --integrations ]] || { echo 'Usage: Tools/check.sh [--offline | --integrations]' >&2; exit 64; }
for file in build.sh Tools/*.sh Tools/T3Fixture/*.sh; do bash -n "$file"; done
plutil -lint Resources/Info.plist Resources/PrivacyInfo.xcprivacy
./Tools/check-role.sh --self-test
(cd Resources/Fish && shasum -a 256 -c ../../Tools/reviewed-fish.sha256 >/dev/null)
if [[ -d Resources/精品角色 ]]; then
  for role in 小紫 橘子团 薄荷啾 斧头仔 月铃喵 大肥鱼; do
    ./Tools/check-role.sh --mode full --min-quality premium "Resources/精品角色/$role"
  done
else
  ./Tools/check-role.sh --mode full --min-quality premium Resources/Fish
fi
swift build --scratch-path "$PETBELL_BUILD" -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
swift test --scratch-path "$PETBELL_BUILD" --skip LiveTests
if [[ "$mode" == --integrations ]]; then
  for executable in node orca t3; do command -v "$executable" >/dev/null || { echo "Missing $executable" >&2; exit 1; }; done
  for action in validate inspect check test; do
    orca plugin "$action" ./Integrations/Orca --json | /usr/bin/jq -e '.ok == true' >/dev/null
  done
  Tools/T3Fixture/check.sh
fi
if [[ -n "${PETBELL_APP:-}" ]]; then
  Tools/verify.sh "$PETBELL_APP"
  Tools/verify-relay.sh "$PETBELL_APP"
fi
echo "PetBell verification complete ($mode)"
