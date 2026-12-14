#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
# Some Command Line Tools upgrades leave two definitions of SwiftBridging.
# Shadow only the obsolete map for this compiler invocation. Never edit the SDK.
sdk_swift="$(dirname "$(xcrun -f swiftc)")/../include/swift"
opts=()
if [ -f "$sdk_swift/bridging.modulemap" ] && grep -q 'module SwiftBridging' "$sdk_swift/module.modulemap" 2>/dev/null; then
  : > .build/empty.modulemap
  cat >.build/overlay.yaml <<EOF
{
 "version": 0,
 "roots": [{"type":"file","name":"$(cd "$sdk_swift" && pwd -P)/module.modulemap","external-contents":"$PWD/.build/empty.modulemap"}]
}
EOF
  opts+=(-vfsoverlay "$PWD/.build/overlay.yaml" -Xcc -ivfsoverlay -Xcc "$PWD/.build/overlay.yaml")
fi
exec xcrun swiftc -Xcc -DACCELERATE_NEW_LAPACK -target arm64-apple-macosx15 -swift-version 5 -module-cache-path "$PWD/.build/ModuleCache" -import-objc-header Native/Glass.h "${opts[@]}" "$@"
