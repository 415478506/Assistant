#!/bin/sh
# Type a script or drag a script file from your workspace to insert its path.
set -e

GENERATOR="${BUILD_DIR}/../../SourcePackages/artifacts/objectbox-swift-spm/ObjectBoxGenerator/Contents/MacOS/Sourcery"

if [ ! -x "$GENERATOR" ]; then
    echo "ObjectBox generator 未找到，请先在 Xcode 中解析 Package Dependencies"
    exit 1
fi

IN_PROCESS_SOURCEKIT=1 "$GENERATOR" \
    --sources "${PROJECT_DIR}/AIAssistant" \
    --model-json "${PROJECT_DIR}/AIAssistant/Services/Questions/ObjectBox/model-AIAssistant.json" \
    --output "${PROJECT_DIR}/AIAssistant/Services/Questions/ObjectBox/EntityInfo-AIAssistant.generated.swift" \
    --disableCache

