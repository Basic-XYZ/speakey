#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift test
echo "Speakey · 全部测试通过"
