#!/bin/bash
# nosleep installer
#
# Run via:
#   curl -fsSL https://raw.githubusercontent.com/tmad4000/nosleep/main/install.sh | bash
#
# What this does:
#   1. Downloads nosleep.sh to /usr/local/bin/nosleep
#   2. Makes it executable
#   3. Symlinks /usr/local/bin/nsl → nosleep (opt out with --no-shortcut)
#   4. Offers to run `nosleep --setup`, which writes /etc/sudoers.d/pmset
#      (passwordless pmset; opt out with --no-setup)
#
# Every step is reversible: `nosleep --uninstall` undoes everything.

set -e

NOSLEEP_REPO="${NOSLEEP_REPO:-tmad4000/nosleep}"
NOSLEEP_BRANCH="${NOSLEEP_BRANCH:-main}"
NOSLEEP_URL="https://raw.githubusercontent.com/${NOSLEEP_REPO}/${NOSLEEP_BRANCH}/nosleep.sh"
INSTALL_PATH="/usr/local/bin/nosleep"
SHORTCUT_PATH="/usr/local/bin/nsl"

INSTALL_SHORTCUT=1
OFFER_SETUP=1
for arg in "$@"; do
    case "${arg}" in
        --no-shortcut) INSTALL_SHORTCUT=0 ;;
        --no-setup) OFFER_SETUP=0 ;;
    esac
done

bold=$(tput bold 2>/dev/null || true)
green=$(tput setaf 2 2>/dev/null || true)
yellow=$(tput setaf 3 2>/dev/null || true)
reset=$(tput sgr0 2>/dev/null || true)

say() { echo "${bold}${1}${reset}"; }
ok()  { echo "${green}✓${reset} ${1}"; }
warn(){ echo "${yellow}!${reset} ${1}"; }

if [ "$(uname -s)" != "Darwin" ]; then
    echo "Error: nosleep only supports macOS." >&2
    echo "  Linux equivalent:   systemd-inhibit --what=sleep" >&2
    echo "  Windows equivalent: powercfg /requestsoverride" >&2
    exit 1
fi

say "Installing nosleep from ${NOSLEEP_REPO}@${NOSLEEP_BRANCH}..."

if ! command -v curl >/dev/null 2>&1; then
    echo "Error: curl is required. Install Xcode Command Line Tools and retry." >&2
    exit 1
fi

TMP="$(mktemp -t nosleep.XXXXXX)"
trap 'rm -f "${TMP}"' EXIT

curl -fsSL "${NOSLEEP_URL}" -o "${TMP}"

if ! head -n 1 "${TMP}" | grep -q '^#!/bin/bash'; then
    echo "Error: downloaded file does not look like the nosleep script." >&2
    echo "URL: ${NOSLEEP_URL}" >&2
    exit 1
fi

if [ -w "$(dirname "${INSTALL_PATH}")" ]; then
    mv "${TMP}" "${INSTALL_PATH}"
    chmod 755 "${INSTALL_PATH}"
else
    echo "Installing to ${INSTALL_PATH} (requires sudo for /usr/local/bin)..."
    sudo mv "${TMP}" "${INSTALL_PATH}"
    sudo chmod 755 "${INSTALL_PATH}"
fi
ok "Installed ${INSTALL_PATH}"

if [ "${INSTALL_SHORTCUT}" = "1" ]; then
    if [ -e "${SHORTCUT_PATH}" ] || [ -L "${SHORTCUT_PATH}" ]; then
        existing_target="$(readlink "${SHORTCUT_PATH}" 2>/dev/null || true)"
        if [ "${existing_target}" = "${INSTALL_PATH}" ]; then
            ok "Shortcut ${SHORTCUT_PATH} already points to nosleep"
        else
            warn "Skipping ${SHORTCUT_PATH} shortcut — path already exists (target: ${existing_target:-not a symlink})"
            warn "Remove it manually and re-run with no flags if you want the shortcut."
        fi
    else
        if [ -w "$(dirname "${SHORTCUT_PATH}")" ]; then
            ln -s "${INSTALL_PATH}" "${SHORTCUT_PATH}"
        else
            sudo ln -s "${INSTALL_PATH}" "${SHORTCUT_PATH}"
        fi
        ok "Installed shortcut ${SHORTCUT_PATH} → nosleep (skip with --no-shortcut)"
    fi
fi

# Test the access itself: the rule file can exist without working for this user.
passwordless_ok() {
    if [ "${EUID}" -eq 0 ] && [ -n "${SUDO_USER:-}" ]; then
        sudo -u "${SUDO_USER}" sudo -k -n /usr/bin/pmset -g
    else
        sudo -k -n /usr/bin/pmset -g
    fi
}

if passwordless_ok > /dev/null 2>&1 < /dev/null; then
    ok "Passwordless pmset already configured"
else
    say ""
    say "One-time setup: let nosleep run without asking for your password"
    echo "  Writes ONE sudoers line allowing only /usr/bin/pmset — nothing else."
    reply=n
    # Under `curl | bash`, stdin is this script, so talk to the terminal
    # directly. With no terminal (CI, agents), skip the question.
    if [ "${OFFER_SETUP}" = "1" ] && (: < /dev/tty) 2>/dev/null; then
        printf "Set this up now? [Y/n] " > /dev/tty
        read -r reply < /dev/tty || reply=n
    fi
    case "${reply}" in
        ""|[Yy]*)
            if "${INSTALL_PATH}" --setup < /dev/tty; then
                ok "Passwordless pmset configured"
            else
                warn "Setup didn't finish. Run 'nosleep --setup' to try again."
            fi
            ;;
        *)
            warn "Skipped. nosleep will ask for your password until you run 'nosleep --setup'."
            ;;
    esac
fi

say ""
say "Try it:"
echo "  nosleep --status   # show current sleep state"
echo "  nosleep --on       # disable sleep until --off"
echo "  nosleep --off      # re-enable sleep"
echo "  nosleep 3600       # disable for 1 hour, auto-recover"
echo ""
echo "Uninstall any time: nosleep --uninstall"
