#!/bin/bash
# PUSH — Deferral Reasons EA
# Extension Attribute Type: Script
# Data Type: String
#
# Returns: comma-separated list of reasons the user gave when deferring,
# or "None" if no reasons have been recorded.
#
# Note: requires ui.requireDeferralReason: true in config.yaml for the user
# to be prompted for a reason at deferral time. If that's false (the default),
# this EA will always return "None".

STATE_FILE="/Library/Management/PUSH/state.json"

if [ ! -f "$STATE_FILE" ]; then
    echo "<result>None</result>"
    exit 0
fi

REASONS=$(/usr/bin/python3 -c "
import json
try:
    d = json.load(open('$STATE_FILE'))
    import re, unicodedata
    def clean(text):
        # One line, no control/format characters, no markup that could end <result>.
        text = ''.join(' ' if unicodedata.category(c)[0] in 'CZ' else c for c in str(text))
        text = re.sub(r'[<>&]', ' ', text)
        return ' '.join(text.split())[:200]
    reasons = [r for r in (clean(x) for x in d.get('deferralReasons', [])) if r]
    print(', '.join(reasons)[:1000] if reasons else 'None')
except Exception:
    print('None')
" 2>/dev/null)

echo "<result>${REASONS:-None}</result>"
