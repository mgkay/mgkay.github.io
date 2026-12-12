#!/usr/bin/env bash
# user-prompt-submit.sh — track-changes UserPromptSubmit hook
#
# Event:   UserPromptSubmit (fires when the HUMAN submits a new prompt — never
#          on an AI tool call).
# Purpose: v6 Fix B — this hook is the SOLE authorized writer of the /draft
#          sentinel. Each user turn it first clears any existing sentinel, then
#          — iff the human's own prompt requests drafting — writes a fresh
#          sentinel carrying the authorized marker (TC_DRAFT_AUTH_MARKER). The
#          PreToolUse gate honors a sentinel only if it carries that marker, and
#          only this hook (which the AI cannot trigger) writes it. So the AI can
#          no longer suspend its own tracking: draft-on.sh no longer writes the
#          sentinel, and a forged file lacks the marker.
#
#          "Requests drafting" = the prompt begins with `/draft` or `/tc draft`,
#          OR contains the draft-request marker embedded in commands/draft.md
#          (covers the case where a custom slash command is expanded before the
#          hook sees it).
#
#          9.16.1: the sentinel is keyed by the payload's session_id; this hook
#          clears only its own session's sentinel (default.draft only when no
#          session id exists), so concurrent sessions do not cut each other's
#          /draft short. Also sweeps stale verified-import exemption sentinels.
#
# Stdin:   UserPromptSubmit event JSON (contains a `prompt` field).
# Exit:    0 always.

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=../lib/tc-common.sh
if ! source "${SCRIPT_DIR}/../lib/tc-common.sh" 2>/dev/null; then
  # Still drain stdin so the turn is not blocked.
  if [ ! -t 0 ]; then cat >/dev/null 2>&1 || true; fi
  exit 0
fi

# Capture the event payload (the prompt is needed for draft detection).
PAYLOAD=""
if [ ! -t 0 ]; then
  PAYLOAD="$(cat 2>/dev/null || true)"
fi

# --- Parse the payload ONCE: session id + draft decision ---------------------
# 9.16.1: the sentinel is keyed by the payload's `session_id`, so one session's
# prompt no longer clears another session's /draft. Python prints two lines:
# the (sanitized) session id, or empty; then "draft" or "nodraft". jq is not
# guaranteed on Windows, hence Python.
PARSED=""
if [ -n "$PAYLOAD" ]; then
  PARSED="$(printf '%s' "$PAYLOAD" | python -c '
import sys, json, re
sid, draft = "", "nodraft"
try:
    d = json.load(sys.stdin) or {}
    s = d.get("session_id", "")
    # Only a path-safe id is used as a file name; anything else falls back.
    if isinstance(s, str) and re.fullmatch(r"[A-Za-z0-9._-]{1,128}", s):
        sid = s
    p = d.get("prompt", "")
    if isinstance(p, str):
        t = p.lstrip()
        # Leading /draft or /tc draft (the literal-command case), or the
        # draft-request marker embedded in commands/draft.md (the
        # expanded-command case).
        if re.match(r"/draft(\b|$)", t) or re.match(r"/tc\s+draft(\b|$)", t) \
                or ("TC-DRAFT-REQUEST" in p):
            draft = "draft"
except Exception:
    pass
print(sid)
print(draft)
' 2>/dev/null | tr -d '\r' || true)"
fi
PAYLOAD_SID="$(printf '%s\n' "$PARSED" | sed -n '1p')"
PAYLOAD_DRAFT="$(printf '%s\n' "$PARSED" | sed -n '2p')"
if [ -n "$PAYLOAD_SID" ]; then
  export TC_PAYLOAD_SESSION_ID="$PAYLOAD_SID"
fi

# --- Always clear first (the "one user turn" /draft semantic) ---------------
# Only THIS session's own sentinel; the shared default.draft only when the id
# resolves to "default" (no payload session id), where the two paths coincide.
SENTINEL="$(tc_sentinel_path_draft 2>/dev/null || true)"
if [ -n "$SENTINEL" ]; then
  rm -f "$SENTINEL" 2>/dev/null || true
fi

# --- Write the sentinel only for a human draft request ----------------------
if [ "$PAYLOAD_DRAFT" = "draft" ]; then
  if tc_write_draft_sentinel 2>/dev/null; then
    tc_log "user-prompt-submit.sh: authorized /draft sentinel written (human request)"
  fi
fi

# C6 / Q4: clear stale verified-import exemption sentinels (tc_core.exempt; F2).
tc_sweep_exempt_sentinels 2>/dev/null || true

exit 0
