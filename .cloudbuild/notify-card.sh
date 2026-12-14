#!/usr/bin/env bash
# Shared Google Chat cardsV2 notifier for rns-ros / rns-ros2 / rns-ros2-base-image.
# Env: PHASE (start|finish), REPO_LABEL, TARGET, CLIENT, ARM, PUSH, HAS_PUBLISH (0|1),
#      IMAGE_DESC, WEBHOOK_SECRET, MSG_WEBHOOK_SECRET (optional),
#      PROJECT_ID, BUILD_ID, LOCATION, BRANCH_NAME, SHORT_SHA, COMMIT_SHA, REPO_FULL_NAME.
set -uo pipefail

PHASE="${PHASE:-finish}"
REPO_LABEL="${REPO_LABEL:-repo}"
TARGET="${TARGET:-feature}"
CLIENT="${CLIENT:-0}"
ARM="${ARM:-1}"
PUSH="${PUSH:-1}"
HAS_PUBLISH="${HAS_PUBLISH:-0}"
WEBHOOK_SECRET="${WEBHOOK_SECRET:-rns-ros-webhook}"
MSG_WEBHOOK_SECRET="${MSG_WEBHOOK_SECRET:-}"

AUTHOR=""
COMMIT_MSG=""
if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  AUTHOR=$(git log -1 --format='%an' 2>/dev/null || true)
  COMMIT_MSG=$(git log -1 --format='%s' 2>/dev/null || true)
fi

export PHASE REPO_LABEL TARGET CLIENT ARM PUSH HAS_PUBLISH IMAGE_DESC AUTHOR COMMIT_MSG
export X86_OK=$([ -e /builder/home/.x86-ok ] && echo 1 || echo 0)
export ARM64_OK=$([ -e /builder/home/.arm64-ok ] && echo 1 || echo 0)
export PUB_OK=$([ -e /builder/home/.publish-ok ] && echo 1 || echo 0)

PAYLOAD=$(python3 - <<'PY'
import html, json, os

def g(k, d=""): return os.environ.get(k, d)
def esc(s): return html.escape(s or "", quote=False)

phase      = g("PHASE", "finish")
repo       = g("REPO_LABEL", "repo")
target     = g("TARGET", "feature")
client     = g("CLIENT", "0") == "1"
arm        = g("ARM", "1") == "1"
push       = g("PUSH", "1") == "1"
has_pub    = g("HAS_PUBLISH", "0") == "1"
image_desc = g("IMAGE_DESC", "")
branch     = g("BRANCH_NAME", "unknown")
short_sha  = g("SHORT_SHA", "")
commit_sha = g("COMMIT_SHA", "")
repo_full  = g("REPO_FULL_NAME", "")
project_id = g("PROJECT_ID", "")
build_id   = g("BUILD_ID", "")
location   = g("LOCATION", "asia-southeast1")
author     = g("AUTHOR", "").strip()
msg        = g("COMMIT_MSG", "").strip()
if len(msg) > 90:
    msg = msg[:87] + "..."

x86_ok   = g("X86_OK") == "1"
arm64_ok = g("ARM64_OK") == "1"
pub_ok   = g("PUB_OK") == "1"
overall_ok = (pub_ok if has_pub else (x86_ok and arm64_ok))

build_url = f"https://console.cloud.google.com/cloud-build/builds;region={location}/{build_id}?project={project_id}"
list_url  = f"https://console.cloud.google.com/cloud-build/builds;region={location}?project={project_id}"
commit_url = f"https://github.com/{repo_full}/commit/{commit_sha}" if (repo_full and commit_sha) else ""

target_label = f"{target} (client)" if client else target
subtitle = f"{repo} · {target_label}"

lines = [f"<b>Branch:</b> {esc(branch)}" + (f" ({esc(short_sha)})" if short_sha else "")]
if author:
    lines.append(f"<b>Author:</b> {esc(author)}")
if msg:
    lines.append(f"<b>Commit:</b> {esc(msg)}")

buttons = [{"text": "Open Build", "onClick": {"openLink": {"url": build_url}}}]

if phase == "start":
    title = "🚀 Pipeline Started"
    lines.append(f"<b>Arches:</b> {'x86 + arm64' if arm else 'x86 only'}")
    if not push:
        lines.append("<b>Mode:</b> dry-run (not pushed)")
    lines.append("<i>If another build is already running for this branch, please cancel it.</i>")
    buttons.append({"text": "View / Cancel Builds", "onClick": {"openLink": {"url": list_url}}})
else:
    title = "✅ Pipeline Succeeded" if overall_ok else "❌ Pipeline Failed"
    res = [f"x86 {'✅' if x86_ok else '❌'}"]
    if arm:
        res.append(f"arm64 {'✅' if arm64_ok else '❌'}")
    else:
        res.append("arm64 ⏭ skipped")
    if has_pub and not overall_ok and x86_ok and arm64_ok:
        res.append("publish ❌")
    lines.append(f"<b>Result:</b> {' · '.join(res)}")
    if overall_ok:
        if push and image_desc:
            lines.append(f"<b>Image:</b> <code>{esc(image_desc)}</code>")
        elif not push:
            lines.append("<b>Mode:</b> dry-run (not pushed)")

if commit_url:
    buttons.append({"text": "View Commit", "onClick": {"openLink": {"url": commit_url}}})

card = {
    "cardsV2": [{
        "cardId": f"{repo}-{phase}",
        "card": {
            "header": {"title": title, "subtitle": subtitle},
            "sections": [{
                "widgets": [
                    {"textParagraph": {"text": "<br>".join(lines)}},
                    {"buttonList": {"buttons": buttons}},
                ]
            }]
        }
    }]
}
print(json.dumps(card))
PY
)

if [ "${NOTIFY_DRY_RUN:-0}" = "1" ]; then
  printf '%s\n' "$PAYLOAD"
  exit 0
fi

url=$(gcloud secrets versions access latest --secret="$WEBHOOK_SECRET" 2>/dev/null) || url=
if [ -n "$url" ]; then
  curl -sS --max-time 10 -X POST -H 'Content-Type: application/json; charset=UTF-8' \
    -d "$PAYLOAD" -o /dev/null -w "chat status HTTP %{http_code}\n" "$url" || true
fi

if [ "$PHASE" = "finish" ] && [ -n "$MSG_WEBHOOK_SECRET" ]; then
  msgurl=$(gcloud secrets versions access latest --secret="$MSG_WEBHOOK_SECRET" 2>/dev/null) || msgurl=
  if [ -n "$msgurl" ]; then
    overall=0
    if [ "$HAS_PUBLISH" = "1" ]; then [ "$PUB_OK" = "1" ] && overall=1; else [ "$X86_OK" = "1" ] && [ "$ARM64_OK" = "1" ] && overall=1; fi
    st=$([ "$overall" = "1" ] && echo "finished successfully" || echo "FAILED")
    mbody=$(python3 -c 'import json,sys; print(json.dumps({"text": sys.argv[1]}))' \
      "$REPO_LABEL $st for branch $BRANCH_NAME ($SHORT_SHA)
https://console.cloud.google.com/cloud-build/builds;region=$LOCATION/$BUILD_ID?project=$PROJECT_ID")
    curl -sS --max-time 10 -X POST -H 'Content-Type: application/json; charset=UTF-8' \
      -d "$mbody" -o /dev/null -w "chat msg HTTP %{http_code}\n" "$msgurl" || true
  fi
fi

if [ "$PHASE" = "finish" ]; then
  if [ "$HAS_PUBLISH" = "1" ]; then [ "$PUB_OK" = "1" ]; else [ "$X86_OK" = "1" ] && [ "$ARM64_OK" = "1" ]; fi
fi
