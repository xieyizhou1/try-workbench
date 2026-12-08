#!/bin/bash
set -euo pipefail
cd "$ACCEPTANCE_RUN_DIR/work"
git config --global --add safe.directory /data/projects/try-workbench
git config --global --add safe.directory /data/projects/try-workbench/.git
git clone --no-hardlinks /data/projects/try-workbench source
python3 -m venv "$ACCEPTANCE_RUN_DIR/venv"
"$ACCEPTANCE_RUN_DIR/venv/bin/pip" install --index-url https://mirrors.huaweicloud.com/repository/pypi/simple --timeout 60 --retries 2 Pillow==13.0.0 pillow-heif==1.9.0 requests==2.34.2
"$ACCEPTANCE_RUN_DIR/venv/bin/python" source/scripts/smoke-heic-live.py 2>&1 | tee "$ACCEPTANCE_REPORT_DIR/heic-live.log"
