#!/bin/bash
# Run the test suite. Plain asserts in Tests/CoreTests, no macro plugin involved.
set -euo pipefail
cd "$(dirname "$0")/.."
swift run --quiet CoreTests
