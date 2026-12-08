#!/bin/bash
set -euo pipefail
cd "$ACCEPTANCE_RUN_DIR/work"
git config --global --add safe.directory /data/projects/try-workbench
git config --global --add safe.directory /data/projects/try-workbench/.git
git clone --no-hardlinks /data/projects/try-workbench source
cd source
python3 -m venv "$ACCEPTANCE_RUN_DIR/venv"
"$ACCEPTANCE_RUN_DIR/venv/bin/pip" install --index-url https://mirrors.huaweicloud.com/repository/pypi/simple --timeout 60 --retries 2 -r requirements-server.txt pillow-heif==1.9.0 httpx==0.28.1
mkdir -p "$ACCEPTANCE_RUN_DIR/db/workspace" "$ACCEPTANCE_RUN_DIR/work/outputs"
export OPENTRYON_WORKSPACE_DIR="$ACCEPTANCE_RUN_DIR/db/workspace"
"$ACCEPTANCE_RUN_DIR/venv/bin/python" -m unittest discover -s tests -p 'test_heic*.py' -v 2>&1 | tee "$ACCEPTANCE_REPORT_DIR/backend.log"
cd demo/virtual-tryon
node --experimental-strip-types --test ../../tests/test_image_upload.mjs 2>&1 | tee "$ACCEPTANCE_REPORT_DIR/frontend-upload.log"
npm ci --registry=https://mirrors.huaweicloud.com/repository/npm/ --fetch-timeout=60000 --fetch-retries=2 --no-audit
NEXT_TELEMETRY_DISABLED=1 NEXT_PUBLIC_MEDIA_MCP_DEFAULT=1 NEXT_PUBLIC_WAN_ONLY=1 npm run build 2>&1 | tee "$ACCEPTANCE_REPORT_DIR/frontend-build.log"
