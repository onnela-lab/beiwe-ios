#! /bin/bash

# These tests are very cursory and hacky.
# We literally copy the source file into the test directory before running tests.
# This was done to create tests for survey logic, which was found to have at least 4 bad bugs.

# Clear stale generated copies (ignored, untracked) from before logic moved to BeiweCore; they
# can shadow or conflict with BeiweCore symbols. Tracked files (Mocks, ModelStubs) are kept.
D=tests/Sources/AppSourceCopies
for f in "$D"/*.swift; do
    [ -e "$f" ] && ! git ls-files --error-unmatch "$f" >/dev/null 2>&1 && rm -f "$f"
done
rm -f "$D"/Models/*.swift

{ echo "import Foundation"; sed -n '/^\/\/ BEGIN activeSurveyReplacement/,/^\/\/ END activeSurveyReplacement/p' Beiwe/Common.swift; } > tests/Sources/AppSourceCopies/activeSurveyReplacement.swift
mkdir -p tests/Sources/AppSourceCopies/Models
cp Beiwe/Models/*.swift tests/Sources/AppSourceCopies/Models/
{ echo "import Foundation"; echo "import ObjectMapper"; sed -n "/^\\/\\/ BEGIN modelTransforms/,/^\\/\\/ END modelTransforms/p" Beiwe/Util/MiscHelpers.swift; } > tests/Sources/AppSourceCopies/Models/ModelTransforms.swift
{ echo "import Foundation"; cat Beiwe/Models/GenericSurveyQuestion.swift; } > tests/Sources/AppSourceCopies/Models/GenericSurveyQuestion.swift  # needs Foundation under SwiftPM

mkdir -p tests/Sources/AppEncryption tests/Sources/SwiftyRSA/Pod
cp Beiwe/Util/Crypto.swift Beiwe/Util/Encryption.swift tests/Sources/AppEncryption/
[ -d Pods/SwiftyRSA/Source ] || { echo "Pods/SwiftyRSA missing: run pod install (README) first"; exit 1; }
cp -f Pods/SwiftyRSA/Source/*.swift tests/Sources/SwiftyRSA/Pod/  # -f: Pods files are read-only

cd tests
if [ "${1-}" = "--tsan" ]; then
    ${SP_NICE:-nice -n 15} swift test --sanitize=thread  # BS12: proves survey state isn't raced; BS12_RACE_DEMO=1 adds the unlocked demo
else
    ${SP_NICE:-nice -n 15} swift test -v  # mNICE1: nice 15, keeps the desktop usable
fi
