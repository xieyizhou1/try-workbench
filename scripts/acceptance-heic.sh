#!/bin/bash
set -euo pipefail
inputs=/data/tools/acceptance-inputs/try-workbench
script=$(realpath -e -- "$0")
if [[ -z ${ACCEPTANCE_RUN_DIR:-} ]]; then
    exec /usr/local/bin/nanshuo-acceptance --project try-workbench -- /bin/bash "$script" "$@"
fi
[[ $(id -un) == try-workbench-qa && $ACCEPTANCE_RUN_DIR =~ ^/data/acceptance/try-workbench/[0-9]{8}T[0-9]{6}Z-[a-z0-9_]{8}$ ]]
[[ $PWD == "$ACCEPTANCE_RUN_DIR/work" && $ACCEPTANCE_REPORT_DIR == "$ACCEPTANCE_RUN_DIR/reports" ]]
[[ $TMPDIR == "$ACCEPTANCE_RUN_DIR/tmp" ]]
if [[ $# == 1 ]]; then
    rev=$1
elif [[ $# == 0 ]]; then
    rev=$(readlink "$inputs/current")
else
    exit 2
fi
[[ $rev =~ ^[a-f0-9]{40}$ ]]
[[ $(stat -c %u "$inputs/$rev") == 0 ]]
(cd "$inputs/$rev"; sha256sum --check source.sha256)
[[ $(git get-tar-commit-id < "$inputs/$rev/source.tar") == "$rev" ]]
mkdir source
tar --no-same-owner -xf "$inputs/$rev/source.tar" -C source
cmp "$script" "source/scripts/${script##*/}"
printf '%s\n' "$rev" > "$ACCEPTANCE_REPORT_DIR/commit"
printf 'sealed\n' > "$ACCEPTANCE_REPORT_DIR/WORK_DISPOSABLE"
cd source
python3 -m venv --copies "$ACCEPTANCE_RUN_DIR/work/venv"
"$ACCEPTANCE_RUN_DIR/work/venv/bin/pip" install --index-url https://mirrors.huaweicloud.com/repository/pypi/simple --timeout 60 --retries 2 -r requirements-server.txt pillow-heif==1.9.0 httpx==0.28.1
mkdir -p "$ACCEPTANCE_RUN_DIR/db/workspace" "$ACCEPTANCE_RUN_DIR/work/outputs"
export OPENTRYON_WORKSPACE_DIR="$ACCEPTANCE_RUN_DIR/db/workspace"
"$ACCEPTANCE_RUN_DIR/work/venv/bin/python" -m unittest discover -s tests -p 'test_*.py' -v 2>&1 | tee "$ACCEPTANCE_REPORT_DIR/backend.log"
cd demo/virtual-tryon
node --experimental-strip-types --test ../../tests/test_image_upload.mjs 2>&1 | tee "$ACCEPTANCE_REPORT_DIR/frontend-upload.log"
npm ci --registry=https://mirrors.huaweicloud.com/repository/npm/ --fetch-timeout=60000 --fetch-retries=2 --no-audit
NEXT_TELEMETRY_DISABLED=1 NEXT_PUBLIC_MEDIA_MCP_DEFAULT=1 NEXT_PUBLIC_WAN_ONLY=1 npm run build 2>&1 | tee "$ACCEPTANCE_REPORT_DIR/frontend-build.log"
# Preserve public CA bundles as evidence without relaxing the PEM protection.
site=$("$ACCEPTANCE_RUN_DIR/work/venv/bin/python" -I -c 'import sysconfig; print(sysconfig.get_path("purelib"))')
[[ $(realpath -e "$site") == "$ACCEPTANCE_RUN_DIR"/work/venv/lib/python*/site-packages ]]
for pkg in certifi pip/_vendor/certifi; do
    ca="$site/$pkg/cacert.pem"
    [[ -f "$ca" && $(realpath -e "$ca") == "$ca" ]]
    mv -T -- "$ca" "$ACCEPTANCE_REPORT_DIR/${pkg//\//-}-cacert.pem"
done
