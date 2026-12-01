#! /bin/bash

# These tests are very cursory and hacky.
# We literally copy the source file into the test directory before running tests.
# This was done to create tests for survey logic, which was found to have at least 4 bad bugs.

cp Beiwe/RK/surveyQuestionDisplayLogic.swift tests/Sources/SurveyQuestionDisplayLogic/surveyQuestionDisplayLogic.swift 

{ echo "import Foundation"; sed -n '/^\/\/ BEGIN isoStringToTimeInterval/,/^\/\/ END isoStringToTimeInterval/p' Beiwe/Common.swift; } > tests/Sources/SurveyQuestionDisplayLogic/isoStringToTimeInterval.swift
{ echo "import Foundation"; sed -n '/^\/\/ BEGIN leftBehindFiles/,/^\/\/ END leftBehindFiles/p' Beiwe/Common.swift; } > tests/Sources/SurveyQuestionDisplayLogic/leftBehindFiles.swift
{ echo "import Foundation"; sed -n '/^\/\/ BEGIN fileCountCache/,/^\/\/ END fileCountCache/p' Beiwe/Common.swift; } > tests/Sources/SurveyQuestionDisplayLogic/fileCountCache.swift
{ echo "import Foundation"; sed -n '/^\/\/ BEGIN activeSurveyReplacement/,/^\/\/ END activeSurveyReplacement/p' Beiwe/Common.swift; } > tests/Sources/SurveyQuestionDisplayLogic/activeSurveyReplacement.swift
{ echo "import Foundation"; sed -n '/^\/\/ BEGIN gpsFuzz/,/^\/\/ END gpsFuzz/p' Beiwe/Util/MiscHelpers.swift; } > tests/Sources/SurveyQuestionDisplayLogic/gpsFuzz.swift
mkdir -p tests/Sources/SurveyQuestionDisplayLogic/Models
cp Beiwe/Models/*.swift tests/Sources/SurveyQuestionDisplayLogic/Models/
cp Beiwe/Util/UploadSlots.swift tests/Sources/SurveyQuestionDisplayLogic/Models/  # Models/ is gitignored, so the copy is never committed
{ echo "import Foundation"; echo "import ObjectMapper"; sed -n "/^\\/\\/ BEGIN modelTransforms/,/^\\/\\/ END modelTransforms/p" Beiwe/Util/MiscHelpers.swift; } > tests/Sources/SurveyQuestionDisplayLogic/Models/ModelTransforms.swift
{ echo "import Foundation"; cat Beiwe/Models/GenericSurveyQuestion.swift; } > tests/Sources/SurveyQuestionDisplayLogic/Models/GenericSurveyQuestion.swift  # needs Foundation under SwiftPM

mkdir -p tests/Sources/AppEncryption tests/Sources/SwiftyRSA/Pod
cp Beiwe/Util/Crypto.swift Beiwe/Util/Encryption.swift tests/Sources/AppEncryption/
[ -d Pods/SwiftyRSA/Source ] || { echo "Pods/SwiftyRSA missing: run pod install (README) first"; exit 1; }
cp -f Pods/SwiftyRSA/Source/*.swift tests/Sources/SwiftyRSA/Pod/  # -f: Pods files are read-only

cd tests
if [ "${1-}" = "--tsan" ]; then
    swift test --sanitize=thread  # BS12: proves survey state isn't raced; BS12_RACE_DEMO=1 adds the unlocked demo
else
    swift test -v
fi
