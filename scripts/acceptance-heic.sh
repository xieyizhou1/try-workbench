#!/bin/bash
set -euo pipefail
cd "$ACCEPTANCE_RUN_DIR/work"
git -c safe.directory=/data/projects/try-workbench -c safe.directory=/data/projects/try-workbench/.git clone --no-hardlinks /data/projects/try-workbench source
cd source
python3 -m venv "$ACCEPTANCE_RUN_DIR/venv"
"$ACCEPTANCE_RUN_DIR/venv/bin/pip" install --index-url https://mirrors.huaweicloud.com/repository/pypi/simple --timeout 60 --retries 2 -r requirements-server.txt pillow-heif==1.9.0 httpx==0.28.1
mkdir -p "$ACCEPTANCE_RUN_DIR/db/workspace" "$ACCEPTANCE_RUN_DIR/work/outputs"
export OPENTRYON_WORKSPACE_DIR="$ACCEPTANCE_RUN_DIR/db/workspace"
"$ACCEPTANCE_RUN_DIR/venv/bin/python" -m unittest discover -s tests -p 'test_heic*.py' -v
