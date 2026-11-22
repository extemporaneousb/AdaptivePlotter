#!/bin/zsh
trial_root="${0:A:h}"
if command -v python3 >/dev/null; then
    python3 "$trial_root/review/session.py" serve "$trial_root" --open-browser
    review_status=$?
    if (( review_status == 0 )); then
        exit 0
    fi
else
    print "Python 3.9 or newer is required to open Portrait Judging."
fi
print "Press Return to close."
read -r
exit 1
