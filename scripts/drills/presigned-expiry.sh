#!/usr/bin/env bash
# Presigned URL drill: upload a photo, follow the 307 to S3, fetch it at once (200),
# again after PRESIGN_EXPIRY_SECONDS + 10 s (403 "Request has expired"), and the bare
# object URL without a signature (403: the bucket is private).
#   scripts/drills/presigned-expiry.sh > evidence/presigned-expiry.txt
set -euo pipefail
cd "$(dirname "$0")/.."
URL=$(./alb-url.sh | tr -d '\r')
WAIT="${WAIT:-310}"
echo "Presigned URL expiry test ($(date -u +%FT%TZ)), PRESIGN_EXPIRY_SECONDS=300"
ID=$(curl -sk -X POST "$URL/api/items" -H 'content-type: application/json' -d '{"title":"presign-test"}' | python -c 'import sys,json;print(json.load(sys.stdin)["id"])')
echo "created item id=$ID"
PNG=$(mktemp); printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\0\1\0\0\0\1\x08\x06\0\0\0\x1f\x15\xc4\x89\0\0\0\rIDATx\x9cc\xf8\x0f\0\0\x01\x01\0\x05\x18\xd8N\0\0\0\0IEND\xaeB`\x82' > "$PNG"
F=$(cygpath -m "$PNG" 2>/dev/null || echo "$PNG")   # a Windows curl cannot open /tmp/...
echo "upload: HTTP $(curl -sk -o /dev/null -w '%{http_code}' -F "file=@$F;filename=pixel.png;type=image/png" "$URL/api/items/$ID/attachment")"
LOC=$(curl -sk -o /dev/null -w '%{redirect_url}' "$URL/api/items/$ID/attachment")
echo "GET /api/items/$ID/attachment -> 307 to presigned URL:"
echo "${LOC%%&X-Amz-Credential*}&X-Amz-Credential=…&X-Amz-Signature=…"
echo "t=0s   GET presigned URL: HTTP $(curl -s -o /dev/null -w '%{http_code}' "$LOC")"
sleep "$WAIT"
echo "t=${WAIT}s GET same URL   : HTTP $(curl -s -o "$PNG.body" -w '%{http_code}' "$LOC")"
grep -ao '<Code>[^<]*</Code><Message>[^<]*</Message>' "$PNG.body" || true
echo "bucket object without signature: HTTP $(curl -s -o /dev/null -w '%{http_code}' "${LOC%%\?*}")"
rm -f "$PNG" "$PNG.body"
