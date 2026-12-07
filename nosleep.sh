#!/bin/bash
# nosleep - Prevent your Mac from sleeping (even with the lid closed).
#
# Solves a real problem `caffeinate` does not: caffeinate prevents idle
# sleep, but the moment you close the lid your Mac sleeps anyway and
# your long-running task dies. nosleep flips the underlying pmset knob
# that survives clamshell.
#
# Repo:    https://github.com/tmad4000/nosleep
# License: MIT
# Network: zero. This script only invokes /usr/bin/pmset locally.

set -e

NOSLEEP_VERSION="1.2.0"

LOCK_FILE="/tmp/.nosleep-$(id -u).pid"
DISPLAY_STATE_FILE="/tmp/.nosleep-displaysleep-$(id -u).val"

# Pull --keep-display / -kd out of the args wherever it appears, leaving the
# rest of the positional args (command, duration) untouched.
KEEP_DISPLAY=0
_ARGS=()
for _arg in "$@"; do
    case "${_arg}" in
        --keep-display|-kd)
            KEEP_DISPLAY=1
            ;;
        *)
            _ARGS+=("${_arg}")
            ;;
    esac
done
set -- "${_ARGS[@]+"${_ARGS[@]}"}"

# If a timed-mode timer is already running, kill it (without letting it
# re-enable sleep) so the new invocation restarts the duration from scratch.
# This is what makes triggering nosleep a second time (e.g. via a voice
# command or text-expansion shortcut) act as a "reset the 30 minutes" snooze
# instead of racing two independent timers against each other.
supersede_previous_timer() {
    [ -f "${LOCK_FILE}" ] || return 0
    local old_pid
    old_pid=$(cat "${LOCK_FILE}" 2>/dev/null) || return 0
    if [ -n "${old_pid}" ] && kill -0 "${old_pid}" 2>/dev/null; then
        echo "A nosleep timer is already running (pid ${old_pid}) — restarting it from scratch."
        kill -USR1 "${old_pid}" 2>/dev/null || true
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            kill -0 "${old_pid}" 2>/dev/null || break
            sleep 0.2
        done
    fi
}

show_help() {
    cat << 'EOF'
nosleep - Keep your Mac awake (lid open or closed)

USAGE:
    nosleep [DURATION_SECONDS]    # Timed mode (auto-recovers)
    nosleep on                    # Indefinite mode (until `nosleep off`)
    nosleep off                   # Re-enable sleep
    nosleep status                # Show current sleep state

    Add --keep-display (or -kd) to any of the above to also stop the
    DISPLAY from sleeping — e.g. `nosleep on --keep-display`. Without
    it, the screen still blanks/locks on its normal displaysleep timer
    even though the machine underneath stays awake.

    The installer also creates `nsl` as a short alias for `nosleep`
    (skip with `install.sh --no-shortcut`).

TIMED MODE (default):
    nosleep              # 30 minutes
    nosleep 3600         # 1 hour
    nosleep 28800        # 8 hours

    Timed mode is the SAFE default — sleep auto-recovers when the timer
    expires. If you previously ran `nosleep on` and forgot, running plain
    `nosleep` overrides indefinite mode and re-enables sleep after the
    duration. Use plain `nosleep` as a rescue if you're not sure whether
    you left sleep disabled.

    Running `nosleep` again while a timer is already counting down
    restarts the duration from scratch (snooze behavior) instead of
    racing two timers against each other — handy for a voice command
    or text-expansion trigger you can just repeat.

INDEFINITE MODE:
    nosleep on           # Disables sleep until you run `nosleep off`
    nosleep off          # Re-enable sleep right now

    Aliases: `--on`, `-on`, `-o`  → on
             `--off`, `-off`, `-O` → off
             `--status`, `-s`      → status

DISPLAY SLEEP:
    --keep-display, -kd   Also disable display sleep (screen stays lit,
                           won't lock from idle). Works with `on`, `off`,
                           and timed mode. `nosleep off` (with or without
                           the flag) always restores whatever displaysleep
                           value was in effect before you ran `on`.

OPTIONS:
    -h, --help           Show this help
    -v, --version        Print version
    --setup              Install passwordless sudoers rule for pmset
    --uninstall          Remove the binary, sudoers rule, re-enable sleep
    update               Fetch and install the latest release (opt-in network call)

NOTES:
    - Ctrl+C cleanly re-enables sleep (trap handler).
    - Safe to close the laptop lid while running.
    - No telemetry. The ONLY network call in this script is the opt-in
      `nosleep update` command. Every other command is local-only.

FIRST-TIME SETUP:
    Run `nosleep --setup` once. It writes a sudoers rule that allows
    pmset (and only pmset) to run without a password prompt. Anything
    else still requires your password, so this is a small, scoped grant.

EOF
}

require_macos() {
    if [ "$(uname -s)" != "Darwin" ]; then
        echo "Error: nosleep only supports macOS. On Linux use 'systemd-inhibit', on Windows use 'powercfg'." >&2
        exit 1
    fi
}

setup_sudoers() {
    if [ "${EUID}" -eq 0 ]; then
        echo "Run 'nosleep --setup' as your regular user so it can verify your access." >&2
        return 1
    fi
    local user
    user=$(id -un)
    local rule="${user} ALL=(ALL) NOPASSWD: /usr/bin/pmset"
    echo "Installing passwordless sudoers rule for pmset..."
    echo "  Rule: ${rule}"
    echo "  File: /etc/sudoers.d/pmset"
    echo "(You will be prompted for your password once, to write the file.)"
    echo "${rule}" | sudo tee /etc/sudoers.d/pmset > /dev/null
    sudo chmod 0440 /etc/sudoers.d/pmset
    # Ignore the cached credential from installation and probe without changing settings.
    if ! sudo -k -n /usr/bin/pmset -g > /dev/null; then
        echo "Passwordless pmset verification failed. Check that sudo loads /etc/sudoers.d/pmset." >&2
        return 1
    fi
    echo "Done. You can now run 'nosleep' without a password prompt."
}

update_self() {
    echo "Updating nosleep to the latest release..."
    echo "(Fetching the installer from github.com/tmad4000/nosleep)"
    if ! command -v curl >/dev/null 2>&1; then
        echo "Error: curl is required to update." >&2
        exit 1
    fi
    curl -fsSL "https://raw.githubusercontent.com/tmad4000/nosleep/main/install.sh" | bash
}

uninstall_self() {
    echo "Re-enabling sleep (in case it was disabled)..."
    sudo pmset -a disablesleep 0 2>/dev/null || true
    restore_display 2>/dev/null || true

    local bin="/usr/local/bin/nosleep"
    local shortcut="/usr/local/bin/nsl"

    if [ -L "${shortcut}" ] && [ "$(readlink "${shortcut}")" = "${bin}" ]; then
        echo "Removing ${shortcut} shortcut..."
        sudo rm -f "${shortcut}"
    fi

    if [ -f "${bin}" ]; then
        echo "Removing ${bin}..."
        sudo rm -f "${bin}"
    fi

    if [ -f /etc/sudoers.d/pmset ]; then
        echo "Removing /etc/sudoers.d/pmset..."
        sudo rm -f /etc/sudoers.d/pmset
    fi

    echo "nosleep uninstalled. Sleep is re-enabled."
}

show_status() {
    echo "Current sleep settings:"
    pmset -g | grep -E "(SleepDisabled|sleep|disablesleep|displaysleep)" || true
    echo ""
    if is_sleep_disabled; then
        echo "Sleep is currently DISABLED (Mac will stay awake, including with lid closed)."
    else
        echo "Sleep is currently ENABLED (default behavior)."
    fi
    if [ -f "${DISPLAY_STATE_FILE}" ]; then
        echo "Display sleep is currently DISABLED too (screen stays on, won't lock from idle)."
    fi
}

is_sleep_disabled() {
    # Returns 0 (true) if disablesleep is currently 1. No sudo needed for read.
    pmset -g 2>/dev/null | grep -E "SleepDisabled[[:space:]]+1" >/dev/null 2>&1
}

get_displaysleep() {
    pmset -g 2>/dev/null | awk '/^ *displaysleep/{print $2; exit}'
}

# Idempotent: only remembers the pre-existing displaysleep value the first
# time it's called, so repeated `on --keep-display` invocations (or a timed
# mode that supersedes an `on`) don't clobber the real value with 0.
keep_display_on() {
    if [ ! -f "${DISPLAY_STATE_FILE}" ]; then
        get_displaysleep > "${DISPLAY_STATE_FILE}"
    fi
    sudo pmset -a displaysleep 0
    echo "Display sleep disabled too — screen will stay on and won't lock from idle."
}

restore_display() {
    [ -f "${DISPLAY_STATE_FILE}" ] || return 0
    local prev
    prev=$(cat "${DISPLAY_STATE_FILE}" 2>/dev/null)
    rm -f "${DISPLAY_STATE_FILE}"
    if [ -n "${prev}" ]; then
        sudo pmset -a displaysleep "${prev}"
    fi
}

require_macos

case "${1:-}" in
    -h|--help)
        show_help
        exit 0
        ;;
    -v|--version)
        echo "nosleep ${NOSLEEP_VERSION}"
        exit 0
        ;;
    -s|--status|status)
        show_status
        exit 0
        ;;
    --setup)
        setup_sudoers
        exit 0
        ;;
    --uninstall)
        uninstall_self
        exit 0
        ;;
    update|--update)
        update_self
        exit 0
        ;;
    on|--on|-on|-o)
        echo "Disabling sleep indefinitely..."
        sudo pmset -a disablesleep 1
        if [ "${KEEP_DISPLAY}" -eq 1 ]; then
            keep_display_on
        fi
        echo "Sleep disabled. Options to re-enable:"
        echo "  • 'nosleep off'        — re-enable right now"
        echo "  • 'nosleep'            — auto-recover in 30 minutes (rescue mode)"
        echo "  • 'nosleep <seconds>'  — auto-recover after a specific duration"
        exit 0
        ;;
    off|--off|-off|-O)
        echo "Re-enabling sleep..."
        sudo pmset -a disablesleep 0
        restore_display
        echo "Sleep re-enabled."
        exit 0
        ;;
esac

DURATION=${1:-1800}

if ! [[ "${DURATION}" =~ ^[0-9]+$ ]]; then
    echo "Error: unknown command or invalid duration: ${1}" >&2
    echo "Run 'nosleep --help' for usage." >&2
    exit 1
fi

MINUTES=$((DURATION / 60))
HOURS=$((MINUTES / 60))

format_duration() {
    if [ ${HOURS} -gt 0 ]; then
        printf "%dh %dm" "${HOURS}" "$((MINUTES % 60))"
    else
        printf "%d minutes" "${MINUTES}"
    fi
}

supersede_previous_timer

if is_sleep_disabled; then
    echo "⚠  Sleep is already disabled (probably from 'nosleep on')."
    echo "   Overriding to timed mode — re-enabling sleep in $(format_duration)."
    echo "   (Press Ctrl+C to re-enable sleep right now. Run 'nosleep on' again to go back to indefinite.)"
else
    echo "Disabling sleep for $(format_duration)..."
fi

sudo pmset -a disablesleep 1
if [ "${KEEP_DISPLAY}" -eq 1 ]; then
    keep_display_on
fi
echo $$ > "${LOCK_FILE}"

cleanup() {
    echo ""
    echo "Re-enabling sleep..."
    sudo pmset -a disablesleep 0
    restore_display
    rm -f "${LOCK_FILE}" 2>/dev/null || true
    exit 0
}
trap cleanup INT TERM

# A newer nosleep invocation superseded us — hand off silently. It has
# already (or is about to) written its own PID to the lock file, so don't
# touch it and don't re-enable sleep (or displaysleep) out from under it.
trap 'exit 0' USR1

sleep "${DURATION}"

echo "Time's up. Re-enabling sleep..."
sudo pmset -a disablesleep 0
restore_display
rm -f "${LOCK_FILE}" 2>/dev/null || true
