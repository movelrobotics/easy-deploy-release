#!/usr/bin/env bash
# Dedicated Google Chat cardsV2 notifier for easy-deploy-release.
# Env: PHASE (start|finish), TARGET, PUSH, WEBHOOK_SECRET, MSG_WEBHOOK_SECRET (optional),
#      PROJECT_ID, BUILD_ID, LOCATION, BRANCH_NAME, SHORT_SHA, COMMIT_SHA, REPO_FULL_NAME.
set -uo pipefail

PHASE="${PHASE:-finish}"
TARGET="${TARGET:-master}"
PUSH="${PUSH:-1}"
WEBHOOK_SECRET="${WEBHOOK_SECRET:-rns-ros-webhook}"
MSG_WEBHOOK_SECRET="${MSG_WEBHOOK_SECRET:-}"

AUTHOR=""
COMMIT_MSG=""
if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  AUTHOR=$(git log -1 --format='%an' 2>/dev/null || true)
  COMMIT_MSG=$(git log -1 --format='%s' 2>/dev/null || true)
fi

RELEASES=""
if [ -s /builder/home/.published-releases ]; then
  RELEASES=$(cat /builder/home/.published-releases)
fi

export PHASE TARGET PUSH AUTHOR COMMIT_MSG RELEASES
export REL_OK=$([ -e /builder/home/.release-ok ] && echo 1 || echo 0)

PAYLOAD=$(python3 - <<'PY'
import html, json, os

def g(k, d=""): return os.environ.get(k, d)
def esc(s): return html.escape(s or "", quote=False)

phase      = g("PHASE", "finish")
target     = g("TARGET", "master")
push       = g("PUSH", "1") == "1"
branch     = g("BRANCH_NAME", "master")
short_sha  = g("SHORT_SHA", "")
commit_sha = g("COMMIT_SHA", "")
repo_full  = g("REPO_FULL_NAME", "movelrobotics/easy-deploy-release")
project_id = g("PROJECT_ID", "")
build_id   = g("BUILD_ID", "")
location   = g("LOCATION", "asia-southeast1")
author     = g("AUTHOR", "").strip()
msg        = g("COMMIT_MSG", "").strip()
if len(msg) > 90:
    msg = msg[:87] + "..."
rel_ok     = g("REL_OK") == "1"
rel_lines  = [l.strip() for l in g("RELEASES", "").splitlines() if l.strip()]

build_url    = f"https://console.cloud.google.com/cloud-build/builds;region={location}/{build_id}?project={project_id}"
list_url     = f"https://console.cloud.google.com/cloud-build/builds;region={location}?project={project_id}"
commit_url   = f"https://github.com/{repo_full}/commit/{commit_sha}" if (repo_full and commit_sha) else ""
releases_url = f"https://github.com/{repo_full}/releases"

lines = [f"<b>Branch:</b> {esc(branch)}" + (f" ({esc(short_sha)})" if short_sha else "")]
if author:
    lines.append(f"<b>Author:</b> {esc(author)}")
if msg:
    lines.append(f"<b>Commit:</b> {esc(msg)}")

buttons = []
if phase == "start":
    title = "🚀 Easy Deploy Release Started"
    if not push:
        lines.append("<b>Mode:</b> dry-run (syntax validation only)")
    lines.append("<i>If another build is already running for this branch, please cancel it.</i>")
    buttons.append({"text": "Open Build", "onClick": {"openLink": {"url": build_url}}})
    buttons.append({"text": "View / Cancel Builds", "onClick": {"openLink": {"url": list_url}}})
else:
    if rel_ok:
        title = "✅ Easy Deploy Release Published" if push else "✅ Easy Deploy Validation Passed"
        if push and rel_lines:
            tags = [u.rstrip("/").split("/")[-1] for u in rel_lines]
            lines.append(f"<b>Releases:</b> <code>{esc(', '.join(tags))}</code>")
        elif not push:
            lines.append("<b>Mode:</b> dry-run (not published)")
        if push:
            buttons.append({"text": "View Releases", "onClick": {"openLink": {"url": rel_lines[0] if len(rel_lines) == 1 else releases_url}}})
    else:
        title = "❌ Easy Deploy Release Failed"
    buttons.append({"text": "Open Build", "onClick": {"openLink": {"url": build_url}}})

if commit_url:
    buttons.append({"text": "View Commit", "onClick": {"openLink": {"url": commit_url}}})

card = {
    "cardsV2": [{
        "cardId": f"easy-deploy-{phase}",
        "card": {
            "header": {"title": title, "subtitle": f"easy-deploy-release · {target}"},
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
    st=$([ "$REL_OK" = "1" ] && echo "finished successfully" || echo "FAILED")
    mbody=$(python3 -c 'import json,sys; print(json.dumps({"text": sys.argv[1]}))' \
      "easy-deploy-release $st for branch $BRANCH_NAME ($SHORT_SHA)
https://console.cloud.google.com/cloud-build/builds;region=$LOCATION/$BUILD_ID?project=$PROJECT_ID")
    curl -sS --max-time 10 -X POST -H 'Content-Type: application/json; charset=UTF-8' \
      -d "$mbody" -o /dev/null -w "chat msg HTTP %{http_code}\n" "$msgurl" || true
  fi
fi

if [ "$PHASE" = "finish" ]; then
  [ "$REL_OK" = "1" ]
fi
