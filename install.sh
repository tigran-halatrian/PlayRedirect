#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")" && pwd)"
applications="$HOME/Applications"
agents="$HOME/Library/LaunchAgents"
support="$HOME/Library/Application Support/YandexPlay"
app="$applications/PlayRedirect.app"
previous="$app"
if [[ ! -d "$previous" && -d "$applications/YandexPlay.app" ]]; then
    previous="$applications/YandexPlay.app"
fi
if [[ -d "$previous" && "$(plutil -extract CFBundleIdentifier raw "$previous/Contents/Info.plist")" != local.yandexplay.helper ]]; then
    echo "Another application occupies $previous" >&2
    exit 1
fi
agent="$agents/local.yandexplay.plist"
label="local.yandexplay"
domain="gui/$(id -u)"
destination="$domain/$label"
binary="$app/Contents/MacOS/PlayRedirect"

if [[ "${PLAYREDIRECT_LOCKED:-}" != 1 ]]; then
    mkdir -p "$support"
    exec /usr/bin/lockf -t 0 "$support/update.lock" env PLAYREDIRECT_LOCKED=1 /bin/bash "$0" "$@"
fi
login=keep
if [[ "${1:-}" == install && $# == 2 ]]; then
    case "$2" in
        --login) login=enable;;
        --no-login) login=disable;;
        *) exit 2;;
    esac
    set -- install
fi
command="${1:-install}"
case "$command" in
    install|uninstall) [[ $# -le 1 ]];;
    rollback)
        [[ $# -eq 2 ]]
        if [[ -d "$2/YandexPlay.app" ]]; then app="$applications/YandexPlay.app"; fi
        [[ -d "$2/${app##*/}" ]];;
    *) echo "Usage: $0 [install [--login | --no-login] | uninstall | rollback BACKUP_DIRECTORY]" >&2; exit 2;;
esac

launchctl print "$domain" >/dev/null
mkdir -p "$applications" "$agents" "$support"
work="$(mktemp -d "$applications/.yandexplay-install.XXXXXXXX")"
backup="$(mktemp -d "$support/update-$(date +%Y%m%d-%H%M%S).XXXXXXXX")"
app_moved=0
app_replaced=0
agent_moved=0
agent_replaced=0
agent_unloaded=0
was_loaded=0
was_running=0
login_changed=0
previous_login=enable

running_pids() {
    ps -axo pid=,comm= | awk -v binary="$previous/Contents/MacOS/$(basename "$previous" .app)" '
        {
            pid = $1
            sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "")
            if ($0 == binary) print pid
        }'
}

unload_agent() {
    if launchctl print "$destination" >/dev/null 2>&1; then
        launchctl bootout "$destination"
    fi
}

cleanup() {
    local status=$?
    trap - EXIT INT TERM
    if (( status != 0 )); then
        set +e
        if (( agent_replaced )); then
            unload_agent
            mv "$agent" "$work/failed.plist"
        fi
        if (( app_replaced )); then mv "$app" "$work/Failed.app"; fi
        if (( app_moved )); then mv "$backup/${previous##*/}" "$previous"; fi
        if (( agent_moved )); then mv "$backup/local.yandexplay.plist" "$agent"; fi
        if (( login_changed )); then launchctl "$previous_login" "$destination"; fi
        if (( agent_unloaded && was_loaded )) && [[ -f "$agent" ]]; then
            launchctl bootstrap "$domain" "$agent"
        elif (( agent_unloaded && was_running )) && [[ -d "$previous" ]]; then
            open -g "$previous"
        fi
        echo "Installation failed. Backup location $backup" >&2
    fi
    rm -rf "$work"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ "$command" == rollback ]]; then
    ditto "$2/${app##*/}" "$work/${app##*/}"
    if [[ -f "$2/local.yandexplay.plist" ]]; then
        cp "$2/local.yandexplay.plist" "$work/local.yandexplay.plist"
    fi
elif [[ "$command" == install ]]; then
    if [[ -x "$root/build.sh" ]]; then
        ARCHS="${ARCHS:-arm64 x86_64}" "$root/build.sh" "$work/${app##*/}"
    else
        ditto "$root/PlayRedirect.app" "$work/${app##*/}"
    fi
    config="$work/local.yandexplay.plist"
    plutil -create xml1 "$config"
    plutil -insert Label -string "$label" "$config"
    plutil -insert ProgramArguments -array "$config"
    plutil -insert ProgramArguments.0 -string "$binary" "$config"
    plutil -insert RunAtLoad -bool YES "$config"
    plutil -insert LimitLoadToSessionType -string Aqua "$config"
    plutil -insert KeepAlive -dictionary "$config"
    plutil -insert KeepAlive.Crashed -bool YES "$config"
fi

if [[ "$command" != uninstall ]]; then
    codesign --verify --strict "$work/${app##*/}"
fi
if [[ -f "$work/local.yandexplay.plist" ]]; then
    plutil -lint "$work/local.yandexplay.plist"
fi

if launchctl print "$destination" >/dev/null 2>&1; then was_loaded=1; fi
if [[ -n "$(running_pids)" ]]; then was_running=1; fi
unload_agent
agent_unloaded=1
for pid in $(running_pids); do kill -TERM "$pid" 2>/dev/null || true; done
for attempt in {1..30}; do
    if [[ -z "$(running_pids)" ]]; then break; fi
    sleep 0.1
done
if [[ -n "$(running_pids)" ]]; then echo "PlayRedirect did not exit" >&2; exit 1; fi

if [[ -d "$previous" ]]; then mv "$previous" "$backup/${previous##*/}"; app_moved=1; fi
if [[ -f "$agent" ]]; then mv "$agent" "$backup/local.yandexplay.plist"; agent_moved=1; fi
if [[ "$command" == uninstall ]]; then
    echo "Removed PlayRedirect from Applications and LaunchAgents"
    echo "Backup $backup"
    exit 0
fi
mv "$work/${app##*/}" "$app"
app_replaced=1
if [[ -f "$work/local.yandexplay.plist" ]]; then
    mv "$work/local.yandexplay.plist" "$agent"
    agent_replaced=1
    disabled="$(launchctl print-disabled "$domain")"
    if [[ "$disabled" == *"\"$label\" => disabled"* ]]; then previous_login=disable; fi
    if [[ "$login" == keep ]]; then login="$previous_login"; fi
    if [[ "$login" != "$previous_login" ]]; then
        launchctl "$login" "$destination"
        login_changed=1
    fi
    if [[ "$login" == disable ]]; then
        open -g "$app"
    else
        launchctl bootstrap "$domain" "$agent"
    fi
else
    open -g "$app"
fi
echo "Installed $app"
echo "Backup $backup"
