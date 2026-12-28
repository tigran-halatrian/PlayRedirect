#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
choice="$(/usr/bin/osascript <<'APPLESCRIPT'
if user locale of (system info) starts with "ru" then
    set promptText to "Запускать PlayRedirect при входе в систему?"
    set choices to {"Отмена", "Нет", "Да"}
else
    set promptText to "Start PlayRedirect when you log in?"
    set choices to {"Cancel", "No", "Yes"}
end if
set answer to button returned of (display dialog promptText with title "PlayRedirect" buttons choices default button 3 cancel button 1)
if answer is item 3 of choices then return "--login"
return "--no-login"
APPLESCRIPT
)"
/bin/bash ./install.sh install "$choice"
sleep 1
open "$HOME/Applications/PlayRedirect.app"
