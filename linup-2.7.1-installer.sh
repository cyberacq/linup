#!/bin/bash

################################################################################
# LinUp - Linux Updater - Installer
# Version: 2.7.1
# Description: Cross-distribution installer for the Linux Updater, with
#              swizzin update support on Debian/Ubuntu servers running swizzin.
#              v2.7 merges the multi-distro and swizzin editions into one.
################################################################################

set -e

INSTALLER_VERSION="2.7.1"
INSTALLER_NAME="linup-2.7.1-installer.sh"

# Color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# UTF-8 Braille spinner
SPINNER_CHARS=("⠋" "⠙" "⠹" "⠸" "⠼" "⠴" "⠦" "⠧" "⠇" "⠏")
SPINNER_PID=""

# Installation paths
INSTALL_DIR="/usr/local/bin"
# Config lives under /etc (root-owned). It must NOT live under a user-writable
# $HOME: linup runs as root and reads this file, so a user-writable location
# would let an unprivileged user influence a root process.
CONFIG_DIR="/etc/linup"
LOG_FILE="/var/log/linup.log"
MANPAGE_DIR="/usr/share/man/man1"

# Distribution info
DISTRO_NAME=""
DISTRO_FAMILY=""
ELEVATION_CMD=""

# Scratch files created with mktemp; removed on exit whatever happens
TMP_FILES=()

cleanup() {
    if [ -n "$SPINNER_PID" ]; then
        kill "$SPINNER_PID" 2>/dev/null || true
    fi
    local f
    for f in "${TMP_FILES[@]}"; do
        rm -f "$f" 2>/dev/null || true
    done
}
trap cleanup EXIT

################################################################################
# Helper Functions
################################################################################

start_spinner() {
    local message="$1"
    (
        i=0
        while true; do
            printf "\r\033[K${YELLOW}${SPINNER_CHARS[$i]}${NC} $message"
            i=$(( (i + 1) % ${#SPINNER_CHARS[@]} ))
            sleep 0.1
        done
    ) &
    SPINNER_PID=$!
}

stop_spinner() {
    local status="$1"
    local message="$2"

    if [ -n "$SPINNER_PID" ]; then
        kill $SPINNER_PID 2>/dev/null || true
        wait $SPINNER_PID 2>/dev/null || true
        SPINNER_PID=""
    fi

    if [ "$status" = "success" ]; then
        printf "\r\033[K${GREEN}✓${NC} $message\n"
    elif [ "$status" = "fail" ]; then
        printf "\r\033[K${RED}✗${NC} $message\n"
    else
        printf "\r\033[K$message\n"
    fi
}

print_header() {
    local text="$1"
    local text_length=${#text}
    local border_length=$((text_length + 4))
    local border=$(printf '━%.0s' $(seq 1 $border_length))

    echo -e "${CYAN}${border}${NC}"
    echo -e "${CYAN}  $text${NC}"
    echo -e "${CYAN}${border}${NC}"
}

print_error() {
    echo -e "${RED}✗${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}⚠${NC} $1"
}

print_info() {
    echo -e "${BLUE}ℹ${NC} $1"
}

print_success() {
    echo -e "${GREEN}✓${NC} $1"
}

print_status() {
    echo -e "${BLUE}==>${NC} $1"
}

# Private scratch file (mode 0600, unpredictable name). Never use a fixed /tmp
# path here: when the installer runs as a normal user and elevates per command,
# another local user could pre-create or symlink a fixed path and have their
# content installed as root.
# Sets NEW_TMP. Not called via $(...) so the cleanup list survives.
new_tmp() {
    NEW_TMP=$(mktemp)
    TMP_FILES+=("$NEW_TMP")
}

################################################################################
# Distribution Detection
################################################################################

detect_distro() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        DISTRO_NAME="$NAME"

        case "$ID" in
            ubuntu|debian|linuxmint|pop|elementary|zorin)
                DISTRO_FAMILY="debian"
                ;;
            fedora|rhel|centos|rocky|almalinux)
                DISTRO_FAMILY="redhat"
                ;;
            arch|manjaro|endeavouros|garuda)
                DISTRO_FAMILY="arch"
                ;;
            opensuse*|sles)
                DISTRO_FAMILY="suse"
                ;;
            gentoo)
                DISTRO_FAMILY="gentoo"
                ;;
            alpine)
                DISTRO_FAMILY="alpine"
                ;;
            void)
                DISTRO_FAMILY="void"
                ;;
            *)
                DISTRO_FAMILY="unknown"
                ;;
        esac
    else
        DISTRO_NAME="Unknown"
        DISTRO_FAMILY="unknown"
    fi
}

# swizzin only runs on Debian/Ubuntu, so it is only looked for there.
detect_swizzin() {
    [ "$DISTRO_FAMILY" = "debian" ] || return 1
    if [ -f "/install/.swizzin.lock" ] || [ -d "/etc/swizzin" ]; then
        return 0
    fi
    return 1
}

################################################################################
# Privilege Elevation Detection
################################################################################

detect_elevation() {
    # Check if already root
    if [ "$EUID" -eq 0 ]; then
        ELEVATION_CMD=""
        return 0
    fi

    # Check for sudo
    if command -v sudo &> /dev/null; then
        ELEVATION_CMD="sudo"
        return 0
    fi

    # Check for doas (Alpine, some BSDs)
    if command -v doas &> /dev/null; then
        ELEVATION_CMD="doas"
        return 0
    fi

    # Check for pkexec (PolicyKit)
    if command -v pkexec &> /dev/null; then
        ELEVATION_CMD="pkexec"
        return 0
    fi

    print_error "No privilege elevation command found (sudo/doas/pkexec)"
    return 1
}

elevate() {
    if [ -n "$ELEVATION_CMD" ]; then
        $ELEVATION_CMD "$@"
    else
        "$@"
    fi
}

################################################################################
# Show Help
################################################################################

show_help() {
    cat << EOF
LinUp - Linux Updater - Installer v$INSTALLER_VERSION

USAGE:
    ./$INSTALLER_NAME [OPTIONS]

OPTIONS:
    -h, --help              Show this help message
    -c, --compatibility     Check system compatibility before installing
    -v, --version           Show installer version
    --upgrade               Update an existing installation without asking
                            anything; keeps the current configuration
                            (used by 'linup --update')

DESCRIPTION:
    Installs the Linux Updater (linup) to your system. One installer covers
    every supported distribution. On Debian/Ubuntu servers running swizzin
    it also offers swizzin update support with upgrade protection while a
    kernel reboot is pending.

    Installation includes:
    • Main executable at /usr/local/bin/linup
    • Manual page at /usr/share/man/man1/linup.1.gz
    • Log file at /var/log/linup.log
    • Configuration at /etc/linup/config (root-owned)

    During installation you are also offered (opt-in, declined by default)
    a passwordless-sudo rule so 'sudo linup' won't prompt for a password.
    This installs a scoped /etc/sudoers.d/linup rule (validated with visudo)
    limited to the linup command only; no password is ever stored on disk.

AFTER INSTALLATION:
    sudo linup                  Run the updater
    linup --help                Show help
    linup --compatibility       Check system compatibility
    linup --log                 View log file
    sudo linup --update         Update linup itself
    sudo linup --swizzin-update Update swizzin on its own
    sudo linup --remove         Uninstall linup
    man linup                   Read the manual

REQUIREMENTS:
    • Supported Linux distribution
    • Root privileges or sudo/doas/pkexec

SUPPORTED DISTRIBUTIONS:
    • Debian/Ubuntu (apt), with optional swizzin support
    • Fedora/RHEL/CentOS (dnf/yum)
    • Arch Linux (pacman)
    • openSUSE (zypper)
    • Alpine Linux (apk)
    • Void Linux (xbps)
    • Gentoo (emerge)

EOF
    exit 0
}

show_version() {
    echo "LinUp - Linux Updater - Installer v$INSTALLER_VERSION"
    exit 0
}

################################################################################
# Pre-Installation Compatibility Check
################################################################################

check_compatibility_preinstall() {
    echo ""
    print_header "Pre-Installation Compatibility Check"
    echo ""

    # Detect distribution
    detect_distro
    print_info "Distribution: $DISTRO_NAME"
    print_info "Distribution Family: $DISTRO_FAMILY"
    echo ""

    # Check for package manager
    local pkg_manager_found=false

    if command -v apt &> /dev/null && [ "$DISTRO_FAMILY" = "debian" ]; then
        print_success "Package Manager: apt (Debian/Ubuntu)"
        pkg_manager_found=true
    elif command -v dnf &> /dev/null && [ "$DISTRO_FAMILY" = "redhat" ]; then
        print_success "Package Manager: dnf (Fedora/RHEL)"
        pkg_manager_found=true
    elif command -v yum &> /dev/null && [ "$DISTRO_FAMILY" = "redhat" ]; then
        print_success "Package Manager: yum (CentOS/RHEL)"
        pkg_manager_found=true
    elif command -v pacman &> /dev/null && [ "$DISTRO_FAMILY" = "arch" ]; then
        print_success "Package Manager: pacman (Arch Linux)"
        pkg_manager_found=true
    elif command -v zypper &> /dev/null && [ "$DISTRO_FAMILY" = "suse" ]; then
        print_success "Package Manager: zypper (openSUSE)"
        pkg_manager_found=true
    elif command -v apk &> /dev/null && [ "$DISTRO_FAMILY" = "alpine" ]; then
        print_success "Package Manager: apk (Alpine Linux)"
        pkg_manager_found=true
    elif command -v xbps-install &> /dev/null && [ "$DISTRO_FAMILY" = "void" ]; then
        print_success "Package Manager: xbps (Void Linux)"
        pkg_manager_found=true
    elif command -v emerge &> /dev/null && [ "$DISTRO_FAMILY" = "gentoo" ]; then
        print_success "Package Manager: emerge (Gentoo)"
        pkg_manager_found=true
    fi

    if [ "$pkg_manager_found" = false ]; then
        echo ""
        print_error "No supported package manager found"
        echo ""
        echo "Supported package managers:"
        echo "  • apt (Debian/Ubuntu)"
        echo "  • dnf/yum (Fedora/RHEL/CentOS)"
        echo "  • pacman (Arch Linux)"
        echo "  • zypper (openSUSE)"
        echo "  • apk (Alpine Linux)"
        echo "  • xbps (Void Linux)"
        echo "  • emerge (Gentoo)"
        echo ""
        print_error "Your system is not currently supported"
        exit 1
    fi

    echo ""

    # Check elevation method
    if ! detect_elevation; then
        print_error "No privilege elevation method found"
        echo ""
        echo "Linup requires one of the following:"
        echo "  • sudo"
        echo "  • doas"
        echo "  • pkexec"
        echo "  • root access"
        echo ""
        exit 1
    fi

    if [ -n "$ELEVATION_CMD" ]; then
        print_success "Elevation method: $ELEVATION_CMD"
    else
        print_success "Elevation method: root"
    fi

    # swizzin
    if detect_swizzin; then
        print_success "swizzin: Detected (update support will be offered)"
    elif [ "$DISTRO_FAMILY" = "debian" ]; then
        print_info "swizzin: Not installed"
    else
        print_info "swizzin: Not applicable (Debian/Ubuntu only)"
    fi

    echo ""
    print_success "System is compatible with Linux Updater!"
    echo ""
    echo "Run './$INSTALLER_NAME' to install."
    echo ""

    exit 0
}

################################################################################
# Post-reboot swizzin update (cron)
################################################################################

cron_available() {
    [ -d /etc/cron.d ] || return 1
    if [ -x /usr/sbin/cron ] || command -v cron &> /dev/null || command -v crond &> /dev/null; then
        return 0
    fi
    return 1
}

# 2.6 armed the post-reboot swizzin update as a login prompt in /etc/profile.d,
# which only runs in login shells (not desktop/xrdp terminals, tmux, screen or
# zsh), so it often never appeared. 2.7 uses a one-shot @reboot cron job that
# runs `linup --swizzin-update --after-reboot`. Move a pending update across;
# drop the old script if nothing is pending.
migrate_swizzin_post_reboot() {
    local profile="/etc/profile.d/linup-swizzin-update.sh"
    local flag="$CONFIG_DIR/swizzin-update-pending"
    local cron="/etc/cron.d/linup-swizzin-update"

    [ -f "$profile" ] || return 0

    if [ ! -f "$flag" ]; then
        elevate rm -f "$profile"
        print_success "Upgrade: removed the old swizzin login prompt (no update pending)"
        return 0
    fi

    if ! cron_available; then
        print_info "Upgrade: pending swizzin update kept as a login prompt (cron is not installed)"
        return 0
    fi

    local tmp
    new_tmp
    tmp="$NEW_TMP"
    cat > "$tmp" << EOF
# linup: one-shot swizzin update after a kernel reboot.
# Created $(date '+%Y-%m-%d %H:%M:%S') by the linup $INSTALLER_VERSION installer. linup deletes
# this file once the update has run; it is safe to delete by hand to cancel.
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
HOME=/root
@reboot root /usr/local/bin/linup --swizzin-update --after-reboot >/dev/null 2>&1
EOF
    elevate install -m 644 -o root -g root "$tmp" "$cron"
    elevate rm -f "$profile"
    print_success "Upgrade: the pending swizzin update will now run automatically after the next reboot"
    print_info "If the server has already rebooted since, run it now with: sudo linup --swizzin-update"
}

################################################################################
# Configuration
################################################################################

create_config() {
    local swizzin_support="$1"
    local swizzin_detect="$2"
    local tmp
    new_tmp
    tmp="$NEW_TMP"

    cat > "$tmp" << EOF
# Linup Configuration
# Generated on $(date)
#
# Read by linup as plain key=value booleans; it is never executed.

SWIZZIN_SUPPORT=$swizzin_support
SWIZZIN_DETECT=$swizzin_detect
EOF

    elevate install -m 644 -o root -g root "$tmp" "$CONFIG_DIR/config"
}

################################################################################
# Installation Functions
################################################################################

install_linup_script() {
    start_spinner "Creating linup executable..."
    sleep 1.0

    local tmp
    new_tmp
    tmp="$NEW_TMP"

    cat > "$tmp" << 'LINUP_SCRIPT_EOF'
#!/bin/bash

################################################################################
# LinUp - Linux Updater
# Version: 2.7.1
# Description: Cross-distribution system updater supporting multiple package
#              managers, with swizzin update support and upgrade protection
#              during kernel reboots on Debian/Ubuntu swizzin servers.
################################################################################

set -e

# Script metadata
SCRIPT_VERSION="2.7.1"
SCRIPT_NAME="linup"
# Root-owned config location. linup runs as root; reading config from a
# user-writable $HOME path would be a privilege-escalation vector.
CONFIG_DIR="/etc/linup"
LOG_FILE="/var/log/linup.log"
GITHUB_REPO="cyberacq/linup"

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# Package manager detection
PKG_MANAGER=""
PKG_UPDATE_CMD=""
PKG_UPGRADE_CMD=""
PKG_UPGRADE_SINGLE_CMD=""
PKG_AUTOREMOVE_CMD=""
PKG_LIST_CMD=""
DISTRO_NAME=""
DISTRO_FAMILY=""

# Swizzin detection variables (swizzin is Debian/Ubuntu only)
SWIZZIN_DETECTED=false
SWIZZIN_PATH=""
SWIZZIN_DIR="/etc/swizzin"
SWIZZIN_SUPPORT=false
SWIZZIN_DETECT=false

# Post-reboot swizzin update. After a kernel reboot a one-shot root cron job
# (@reboot) runs `linup --swizzin-update --after-reboot`, which updates swizzin
# and then removes the cron file and the flag. The older login-prompt script in
# /etc/profile.d is only used as a fallback when cron is not available: it only
# runs in login shells, so desktop/xrdp terminals, tmux, screen and zsh never
# showed it.
SWIZZIN_FLAG="/etc/linup/swizzin-update-pending"
SWIZZIN_RESULT="/etc/linup/swizzin-update-result"
SWIZZIN_CRON="/etc/cron.d/linup-swizzin-update"
SWIZZIN_PROFILE="/etc/profile.d/linup-swizzin-update.sh"
SWIZZIN_LOCK="/run/lock/linup-swizzin.lock"
# Present (with linup's PID) while the post-reboot update is in progress; on
# tmpfs, so it can never outlive the boot it belongs to.
SWIZZIN_RUNNING="/run/linup-swizzin-update.running"
# Login message (pam_motd runs /etc/update-motd.d at every SSH/console login,
# whatever the user's shell) reporting the post-reboot update's state.
SWIZZIN_MOTD="/etc/update-motd.d/90-linup-swizzin"
# Extra settle time after systemd reports boot finished, in seconds.
SWIZZIN_BOOT_SETTLE=120
BOX_LOCK_FAILURE=false

################################################################################
# Logging Function
################################################################################

log_action() {
    # Only log if running as root to avoid permission errors
    if [ "$EUID" -eq 0 ]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$LOG_FILE" 2>/dev/null || true
    fi
}

################################################################################
# Helper Functions
################################################################################

print_status() {
    echo -e "${BLUE}==>${NC} $1"
    log_action "STATUS: $1"
}

print_success() {
    echo -e "${GREEN}✓${NC} $1"
    log_action "SUCCESS: $1"
}

print_warning() {
    echo -e "${YELLOW}⚠${NC} $1"
    log_action "WARNING: $1"
}

print_error() {
    echo -e "${RED}✗${NC} $1"
    log_action "ERROR: $1"
}

print_info() {
    echo -e "${BLUE}ℹ${NC} $1"
    log_action "INFO: $1"
}

print_header() {
    local text="$1"
    local text_length=${#text}
    local border_length=$((text_length + 4))
    local border=$(printf '━%.0s' $(seq 1 $border_length))

    echo -e "${CYAN}${border}${NC}"
    echo -e "${CYAN}  $text${NC}"
    echo -e "${CYAN}${border}${NC}"
}

################################################################################
# Configuration Loading
################################################################################

load_config() {
    local cfg="$CONFIG_DIR/config"
    [ -f "$cfg" ] || return 0

    # SECURITY: never 'source' the config. linup runs as root, so executing the
    # file would run arbitrary code as root if it were ever writable by a
    # non-root user. Refuse a config that is not owned by root, then parse only
    # the two known keys as strict booleans — no shell evaluation, no code path
    # by which the file's contents can execute.
    local owner
    owner=$(stat -c '%U' "$cfg" 2>/dev/null || echo "")
    if [ "$owner" != "root" ]; then
        print_warning "Ignoring $cfg: not owned by root (possible tampering)."
        return 0
    fi

    local val
    val=$(grep -E '^SWIZZIN_SUPPORT=(true|false)$' "$cfg" | tail -n1 | cut -d= -f2 || true)
    [ -n "$val" ] && SWIZZIN_SUPPORT="$val"
    val=$(grep -E '^SWIZZIN_DETECT=(true|false)$' "$cfg" | tail -n1 | cut -d= -f2 || true)
    [ -n "$val" ] && SWIZZIN_DETECT="$val"
    return 0
}

save_config() {
    mkdir -p "$CONFIG_DIR"
    chown root:root "$CONFIG_DIR" 2>/dev/null || true
    cat > "$CONFIG_DIR/config" << EOF
# Linup Configuration
#
# Read by linup as plain key=value booleans; it is never executed.

SWIZZIN_SUPPORT=$SWIZZIN_SUPPORT
SWIZZIN_DETECT=$SWIZZIN_DETECT
EOF
    chown root:root "$CONFIG_DIR/config" 2>/dev/null || true
    chmod 644 "$CONFIG_DIR/config" 2>/dev/null || true
}

################################################################################
# Distribution Detection
################################################################################

detect_distro() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        DISTRO_NAME="$NAME"

        # Detect distribution family
        case "$ID" in
            ubuntu|debian|linuxmint|pop|elementary|zorin)
                DISTRO_FAMILY="debian"
                ;;
            fedora|rhel|centos|rocky|almalinux)
                DISTRO_FAMILY="redhat"
                ;;
            arch|manjaro|endeavouros|garuda)
                DISTRO_FAMILY="arch"
                ;;
            opensuse*|sles)
                DISTRO_FAMILY="suse"
                ;;
            gentoo)
                DISTRO_FAMILY="gentoo"
                ;;
            alpine)
                DISTRO_FAMILY="alpine"
                ;;
            void)
                DISTRO_FAMILY="void"
                ;;
            *)
                DISTRO_FAMILY="unknown"
                ;;
        esac
    else
        DISTRO_NAME="Unknown"
        DISTRO_FAMILY="unknown"
    fi
}

detect_package_manager() {
    # APT (Debian/Ubuntu)
    if command -v apt &> /dev/null && [ "$DISTRO_FAMILY" = "debian" ]; then
        PKG_MANAGER="apt"
        PKG_UPDATE_CMD="apt update"
        PKG_UPGRADE_CMD="apt upgrade -y"
        PKG_UPGRADE_SINGLE_CMD="apt install --only-upgrade -y"
        PKG_AUTOREMOVE_CMD="apt autoremove -y"
        PKG_LIST_CMD="apt list --upgradable 2>/dev/null | grep -v 'Listing' | grep -v 'phased'"
        return 0
    fi

    # DNF (Fedora/RHEL 8+)
    if command -v dnf &> /dev/null && [ "$DISTRO_FAMILY" = "redhat" ]; then
        PKG_MANAGER="dnf"
        PKG_UPDATE_CMD="dnf check-update"
        PKG_UPGRADE_CMD="dnf upgrade -y"
        PKG_UPGRADE_SINGLE_CMD="dnf upgrade -y --best"
        PKG_AUTOREMOVE_CMD="dnf autoremove -y"
        PKG_LIST_CMD="dnf list updates"
        return 0
    fi

    # YUM (CentOS/RHEL 7)
    if command -v yum &> /dev/null && [ "$DISTRO_FAMILY" = "redhat" ]; then
        PKG_MANAGER="yum"
        PKG_UPDATE_CMD="yum check-update"
        PKG_UPGRADE_CMD="yum update -y"
        PKG_UPGRADE_SINGLE_CMD="yum update -y"
        PKG_AUTOREMOVE_CMD="yum autoremove -y"
        PKG_LIST_CMD="yum list updates"
        return 0
    fi

    # Pacman (Arch Linux)
    if command -v pacman &> /dev/null && [ "$DISTRO_FAMILY" = "arch" ]; then
        PKG_MANAGER="pacman"
        PKG_UPDATE_CMD="pacman -Sy"
        PKG_UPGRADE_CMD="pacman -Syu --noconfirm"
        PKG_UPGRADE_SINGLE_CMD="pacman -S --noconfirm"
        PKG_AUTOREMOVE_CMD="pacman -Rns \$(pacman -Qtdq) --noconfirm"
        PKG_LIST_CMD="pacman -Qu"
        return 0
    fi

    # Zypper (openSUSE)
    if command -v zypper &> /dev/null && [ "$DISTRO_FAMILY" = "suse" ]; then
        PKG_MANAGER="zypper"
        PKG_UPDATE_CMD="zypper refresh"
        PKG_UPGRADE_CMD="zypper update -y"
        PKG_UPGRADE_SINGLE_CMD="zypper update -y"
        PKG_AUTOREMOVE_CMD="zypper packages --unneeded | awk -F'|' 'NR>4 {print \$3}' | xargs zypper remove -y"
        PKG_LIST_CMD="zypper list-updates"
        return 0
    fi

    # APK (Alpine Linux)
    if command -v apk &> /dev/null && [ "$DISTRO_FAMILY" = "alpine" ]; then
        PKG_MANAGER="apk"
        PKG_UPDATE_CMD="apk update"
        PKG_UPGRADE_CMD="apk upgrade"
        PKG_UPGRADE_SINGLE_CMD="apk add -u"
        PKG_AUTOREMOVE_CMD="apk cache clean"
        PKG_LIST_CMD="apk version -v -l '<'"
        return 0
    fi

    # XBPS (Void Linux)
    if command -v xbps-install &> /dev/null && [ "$DISTRO_FAMILY" = "void" ]; then
        PKG_MANAGER="xbps"
        PKG_UPDATE_CMD="xbps-install -S"
        PKG_UPGRADE_CMD="xbps-install -yu"
        PKG_UPGRADE_SINGLE_CMD="xbps-install -yu"
        PKG_AUTOREMOVE_CMD="xbps-remove -yo"
        PKG_LIST_CMD="xbps-install -un"
        return 0
    fi

    # Emerge (Gentoo)
    if command -v emerge &> /dev/null && [ "$DISTRO_FAMILY" = "gentoo" ]; then
        PKG_MANAGER="emerge"
        PKG_UPDATE_CMD="emerge --sync"
        PKG_UPGRADE_CMD="emerge -uDU @world"
        PKG_UPGRADE_SINGLE_CMD="emerge -u"
        PKG_AUTOREMOVE_CMD="emerge --depclean"
        PKG_LIST_CMD="emerge -pvu @world | grep -E '^\['"
        return 0
    fi

    return 1
}

################################################################################
# Compatibility Check
################################################################################

check_compatibility() {
    echo ""
    print_header "System Compatibility Check"
    echo ""

    # Detect distribution
    detect_distro
    print_status "Distribution: $DISTRO_NAME"
    print_status "Distribution Family: $DISTRO_FAMILY"
    echo ""

    # Detect package manager
    if detect_package_manager; then
        print_success "Package Manager: $PKG_MANAGER"
        echo ""
        echo "Commands that will be used:"
        echo "  Update:              $PKG_UPDATE_CMD"
        echo "  Upgrade (all):       $PKG_UPGRADE_CMD"
        echo "  Upgrade (specific):  $PKG_UPGRADE_SINGLE_CMD <package>"
        echo "  Autoremove:          $PKG_AUTOREMOVE_CMD"
        echo ""
        print_success "System is compatible!"
    else
        print_error "No supported package manager found"
        echo ""
        echo "Supported package managers:"
        echo "  • apt (Debian/Ubuntu)"
        echo "  • dnf/yum (Fedora/RHEL/CentOS)"
        echo "  • pacman (Arch Linux)"
        echo "  • zypper (openSUSE)"
        echo "  • apk (Alpine Linux)"
        echo "  • xbps (Void Linux)"
        echo "  • emerge (Gentoo)"
        echo ""
        print_error "Your system is not currently supported"
        exit 1
    fi

    # swizzin status
    echo ""
    load_config
    if [ "$DISTRO_FAMILY" = "debian" ]; then
        detect_swizzin
        if [ "$SWIZZIN_DETECTED" = true ]; then
            if [ "$SWIZZIN_SUPPORT" = true ]; then
                print_success "swizzin: Detected, update support enabled"
            else
                print_info "swizzin: Detected, update support disabled (set SWIZZIN_SUPPORT=true in $CONFIG_DIR/config)"
            fi
        else
            print_info "swizzin: Not installed"
        fi
        if [ -f "$SWIZZIN_FLAG" ]; then
            if [ -f "$SWIZZIN_CRON" ]; then
                print_info "swizzin: Update scheduled to run automatically after the next reboot (cron)"
            elif [ -f "$SWIZZIN_PROFILE" ]; then
                print_info "swizzin: Update pending; you will be asked at your next login"
            else
                print_info "swizzin: Update pending; run 'sudo linup --swizzin-update'"
            fi
        fi
        if [ "$SWIZZIN_DETECTED" = true ] && ! cron_available; then
            print_warning "swizzin: cron not found; post-reboot updates fall back to a login prompt"
        fi
    else
        print_info "swizzin: Not applicable (Debian/Ubuntu only)"
    fi

    # Check dependencies
    echo ""
    print_status "Checking dependencies..."

    local missing_deps=()

    # Check for systemd (for reboot detection)
    if ! command -v systemctl &> /dev/null; then
        missing_deps+=("systemd")
    fi

    if [ ${#missing_deps[@]} -eq 0 ]; then
        print_success "All dependencies satisfied"
    else
        print_warning "Optional dependencies missing: ${missing_deps[*]}"
        echo "  Some features may be limited"
    fi

    echo ""
    exit 0
}

################################################################################
# Version and Help Functions
################################################################################

show_version() {
    echo "LinUp - Linux Updater version $SCRIPT_VERSION"
    exit 0
}

show_help() {
    cat << EOF
LinUp - Linux Updater v$SCRIPT_VERSION - Cross-Distribution Update Manager
https://github.com/cyberacq/linup

USAGE:
    $SCRIPT_NAME [OPTIONS]

DESCRIPTION:
    Comprehensive system updater supporting multiple Linux distributions and
    package managers with intelligent update handling. On Debian/Ubuntu
    servers running swizzin it also updates swizzin, and holds that update
    back while a kernel reboot is pending.

OPTIONS:
    -h, --help              Display this help message
    -v, --version           Display version information
    -l, --log               View the linup log file
    -c, --compatibility     Check system compatibility
    -u, --update            Update linup itself to the latest release
    -s, --swizzin-update    Update swizzin now (Debian/Ubuntu with swizzin)
    -r, --remove            Uninstall linup

SUPPORTED DISTRIBUTIONS:
    • Debian/Ubuntu (apt), with optional swizzin support
    • Fedora/RHEL/CentOS (dnf/yum)
    • Arch Linux (pacman)
    • openSUSE (zypper)
    • Alpine Linux (apk)
    • Void Linux (xbps)
    • Gentoo (emerge)

FEATURES:
    • Automatic package manager detection
    • Interactive update selection with numbered packages
    • Selective package upgrades using --only-upgrade equivalent
    • Tiered reboot management: required (kernel/libc/systemd/dbus) vs
      recommended (libssl/openssl/libgnutls)
    • Stale library detection via /proc maps for distros without reboot flags
    • swizzin: Automatic detection and safe updating (Debian/Ubuntu)
    • swizzin: Updates held back during a pending kernel reboot, then run
      automatically once the server has finished booting (one-shot cron
      job), with progress and result shown in the SSH login message
    • Optional passwordless sudo (scoped /etc/sudoers.d rule, no stored password)
    • Package cleanup and autoremove
    • Comprehensive logging

EXAMPLES:
    # Run the updater interactively
    sudo $SCRIPT_NAME

    # Check system compatibility
    $SCRIPT_NAME --compatibility

    # View the log file
    $SCRIPT_NAME --log

    # Update linup itself (not your system packages)
    sudo $SCRIPT_NAME --update

    # Update swizzin on its own
    sudo $SCRIPT_NAME --swizzin-update

    # Uninstall linup
    sudo $SCRIPT_NAME --remove

REQUIREMENTS:
    • Must be run as root or with sudo for update operations
    • Supported Linux distribution
    • Compatible package manager
    • Optional: swizzin installation (Debian/Ubuntu)
    • Optional: curl or wget (for --update)

AUTHOR:
    cyberacq - https://github.com/cyberacq/linup

EOF
    exit 0
}

show_log() {
    if [ -f "$LOG_FILE" ]; then
        # SECURITY: linup may be invoked as root (sudo linup --log). A normal
        # pager lets the user spawn a shell (e.g. '!sh' in less) — a root shell
        # escape. LESSSECURE=1 disables shell/pipe/examine commands; fall back to
        # cat if less is unavailable.
        if command -v less &> /dev/null; then
            LESSSECURE=1 less "$LOG_FILE"
        else
            cat "$LOG_FILE"
        fi
    else
        echo "Log file not found at $LOG_FILE"
    fi
    exit 0
}

################################################################################
# Self-Update (linup --update)
################################################################################

# fetch_url URL FILE
fetch_url() {
    if command -v curl &> /dev/null; then
        curl -fsSL --proto '=https' --connect-timeout 20 --max-time 300 -o "$2" "$1"
    else
        wget -q -T 30 -O "$2" "$1"
    fi
}

# Succeeds when version $1 is newer than version $2.
version_newer() {
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" = "$1" ]
}

# Installs the latest published GitHub release. The installer runs as root, so
# it is only run if its SHA-256 matches the digest GitHub recorded when the
# file was uploaded. Every path ends in exit: this function replaces the very
# file it was loaded from.
self_update() {
    if [ "$EUID" -ne 0 ]; then
        print_error "Updating linup requires root privileges (sudo linup --update)"
        exit 1
    fi
    if ! command -v curl &> /dev/null && ! command -v wget &> /dev/null; then
        print_error "curl or wget is needed to download updates"
        exit 1
    fi
    if ! command -v sha256sum &> /dev/null; then
        print_error "sha256sum is needed to verify updates"
        exit 1
    fi

    echo ""
    print_header "LinUp Self-Update"
    print_status "Checking for a new version of linup..."

    # Private directory (mode 0700), removed on exit whatever happens
    UPDATE_TMP=$(mktemp -d)
    trap 'rm -rf "$UPDATE_TMP"' EXIT

    if ! fetch_url "https://api.github.com/repos/$GITHUB_REPO/releases/latest" "$UPDATE_TMP/release.json"; then
        print_error "Could not reach GitHub to check for updates; nothing was changed"
        exit 1
    fi

    # Keep only the string fields needed, one per line, in document order.
    # Quotes inside the release notes are escaped (\"), so they cannot match.
    local fields tag latest
    fields=$(grep -oE '"(tag_name|digest|browser_download_url)": *"[^"\\]*"' "$UPDATE_TMP/release.json" | sed -E 's/^"([a-z_]+)": *"(.*)"$/\1 \2/' || true)
    tag=$(printf '%s\n' "$fields" | awk '$1 == "tag_name" {print $2; exit}')
    if ! [[ "$tag" =~ ^v[0-9]+(\.[0-9]+)*$ ]]; then
        print_error "Could not read the latest version from GitHub; nothing was changed"
        exit 1
    fi
    latest="${tag#v}"

    if [ "$latest" = "$SCRIPT_VERSION" ]; then
        print_success "linup is already up to date (v$SCRIPT_VERSION)"
        exit 0
    fi
    if ! version_newer "$latest" "$SCRIPT_VERSION"; then
        print_info "This linup (v$SCRIPT_VERSION) is newer than the latest release (v$latest); nothing to do"
        exit 0
    fi

    # Within each asset GitHub lists the digest before the download URL.
    local url digest installer
    url="https://github.com/$GITHUB_REPO/releases/download/$tag/linup-$latest-installer.sh"
    digest=$(printf '%s\n' "$fields" | awk -v url="$url" '
        $1 == "digest" {d = $2}
        $1 == "browser_download_url" {if ($2 == url) {print d; exit} d = ""}')
    digest="${digest#sha256:}"
    if ! [[ "$digest" =~ ^[0-9a-f]{64}$ ]]; then
        print_error "Release v$latest has no installer with a SHA-256 checksum; nothing was changed"
        exit 1
    fi

    print_status "Downloading linup v$latest (installed: v$SCRIPT_VERSION)..."
    installer="$UPDATE_TMP/linup-$latest-installer.sh"
    if ! fetch_url "$url" "$installer"; then
        print_error "Download failed; nothing was changed"
        exit 1
    fi

    if [ "$(sha256sum "$installer" | awk '{print $1}')" != "$digest" ]; then
        print_error "The download does not match its published checksum; nothing was changed"
        exit 1
    fi
    print_success "Checksum verified"

    # Run through bash: /tmp may be mounted noexec.
    if ! bash "$installer" --upgrade < /dev/null; then
        print_error "The v$latest installer reported an error; see the output above"
        exit 1
    fi

    print_success "linup updated from v$SCRIPT_VERSION to v$latest"
    exit 0
}

################################################################################
# Uninstall Function
################################################################################

uninstall_linup() {
    if [ "$EUID" -ne 0 ]; then
        print_error "Uninstalling linup requires root privileges"
        exit 1
    fi

    echo ""
    print_header "Uninstall Linup"
    echo ""

    print_warning "This will remove linup from your system"
    echo ""
    read -p "Are you sure you want to uninstall linup? (y/N): " confirm

    case "${confirm,,}" in
        y|yes)
            ;;
        *)
            echo "Uninstall cancelled"
            exit 0
            ;;
    esac

    echo ""

    # Remove executable
    if [ -f "/usr/local/bin/linup" ]; then
        rm -f "/usr/local/bin/linup"
        print_success "Removed linup executable"
    fi

    # Remove manpage
    if [ -f "/usr/share/man/man1/linup.1.gz" ]; then
        rm -f "/usr/share/man/man1/linup.1.gz"
        if command -v mandb &> /dev/null; then
            mandb -q 2>/dev/null || true
        fi
        print_success "Removed manual page"
    fi

    # Remove passwordless sudo rule if it was installed
    if [ -f "/etc/sudoers.d/linup" ]; then
        rm -f "/etc/sudoers.d/linup"
        print_success "Removed passwordless sudo rule"
    fi

    # Remove post-reboot swizzin update (cron job, login prompt and flag)
    if [ -f "$SWIZZIN_CRON" ] || [ -f "$SWIZZIN_PROFILE" ] || [ -f "$SWIZZIN_FLAG" ] || [ -f "$SWIZZIN_MOTD" ]; then
        rm -f "$SWIZZIN_CRON" "$SWIZZIN_PROFILE" "$SWIZZIN_FLAG" "$SWIZZIN_RESULT" "$SWIZZIN_MOTD" "$SWIZZIN_RUNNING"
        print_success "Removed swizzin post-reboot update and login message"
    fi

    # Remove legacy systemd service if present from a prior install
    if [ -f "/etc/systemd/system/swizzin-update-once.service" ]; then
        if command -v systemctl &> /dev/null; then
            systemctl disable swizzin-update-once.service 2>/dev/null || true
        fi
        rm -f "/etc/systemd/system/swizzin-update-once.service"
        rm -f "/usr/local/bin/swizzin-update-once.sh"
        if command -v systemctl &> /dev/null; then
            systemctl daemon-reload 2>/dev/null || true
        fi
        print_success "Removed legacy swizzin update service"
    fi

    # Ask about configuration
    echo ""
    read -p "Delete configuration directory ($CONFIG_DIR)? (y/N): " del_config

    case "${del_config,,}" in
        y|yes)
            if [ -d "$CONFIG_DIR" ]; then
                rm -rf "$CONFIG_DIR"
                print_success "Removed configuration directory"
            fi
            ;;
        *)
            echo "Configuration directory preserved"
            ;;
    esac

    # Ask about log file
    echo ""
    read -p "Delete log file ($LOG_FILE)? (y/N): " del_log

    case "${del_log,,}" in
        y|yes)
            if [ -f "$LOG_FILE" ]; then
                rm -f "$LOG_FILE"
                print_success "Removed log file"
            fi
            ;;
        *)
            echo "Log file preserved"
            ;;
    esac

    echo ""
    print_success "Linup has been uninstalled"
    echo ""

    exit 0
}

################################################################################
# Reboot Detection Functions
################################################################################

# Returns 0 when a newer kernel is installed than the one running. Used both
# for the reboot prompt and to guard swizzin updates.
check_kernel_reboot_needed() {
    # Debian/Ubuntu: the reboot-required flag, with the package list behind it
    if [ -f /var/run/reboot-required ]; then
        if [ -r /var/run/reboot-required.pkgs ]; then
            if grep -q "linux-image" /var/run/reboot-required.pkgs 2>/dev/null; then
                return 0
            fi
        elif [ "$PKG_MANAGER" = "apt" ]; then
            # No .pkgs file (not every system writes one, and it can be absent
            # when the flag was set by something other than apt). Fail safe: if
            # the newest installed kernel image is not the one running, treat the
            # pending reboot as a kernel reboot rather than updating swizzin
            # underneath it.
            local newest
            newest=$(ls -1 /boot/vmlinuz-* 2>/dev/null | sed 's|.*/vmlinuz-||' | sort -V | tail -n1 || true)
            if [ -n "$newest" ] && [ "$newest" != "$(uname -r)" ]; then
                return 0
            fi
        fi
    fi

    # Check if running kernel differs from installed
    local running_kernel
    local installed_kernel=""
    running_kernel=$(uname -r)

    case "$PKG_MANAGER" in
        apt)
            # grep 'linux-image-[0-9]' excludes metapackages like linux-image-generic
            # which would otherwise produce "generic" != uname -r.
            # Extract the version suffix first, then version-sort the clean
            # strings: sorting the raw `dpkg -l` lines with `sort -V -k3` keys
            # on field 3 *through end of line* (the padded description column),
            # which corrupts the ordering and returns the OLDEST kernel — a
            # false "reboot required" on every run.
            installed_kernel=$(dpkg -l 2>/dev/null | grep ^ii | awk '{print $2}' | grep -E '^linux-image-[0-9]' | sed 's/linux-image-//' | sort -V | tail -1 || true)
            ;;
        dnf|yum)
            installed_kernel=$(rpm -q kernel 2>/dev/null | sed 's/^kernel-//' | sort -V | tail -1 || true)
            ;;
        pacman)
            # pacman reports versions as "6.6.1.arch1-1" while uname -r says
            # "6.6.1-arch1-1", so the two never compare equal. Arch removes the
            # old kernel's module tree on upgrade instead, so a missing
            # /usr/lib/modules/$(uname -r) means a newer kernel is waiting.
            if [ -d /usr/lib/modules ] && [ ! -d "/usr/lib/modules/$running_kernel" ]; then
                return 0
            fi
            return 1
            ;;
    esac

    # Only return true if we actually found a different kernel
    if [ -n "$installed_kernel" ] && [ "$running_kernel" != "$installed_kernel" ]; then
        return 0
    fi

    return 1
}

# Returns a newline-separated list of process names holding deleted *shared
# library* (.so) mappings. Matching bare '(deleted)' is too broad: long-running
# processes routinely hold deleted /memfd:, /SYSV (shm), dconf, semaphore and
# similar runtime mappings that have nothing to do with package updates, which
# made the critical-reboot fallback fire on essentially every run. Restrict to
# deleted .so mappings so only a genuine library replacement counts.
get_stale_processes() {
    find /proc -maxdepth 2 -name maps -readable 2>/dev/null \
        | xargs grep -lE '\.so[.0-9]*[[:space:]]+\(deleted\)' 2>/dev/null \
        | awk -F/ '{print $3}' \
        | sort -u \
        | while read -r pid; do cat "/proc/$pid/comm" 2>/dev/null; done \
        | sort -u
}

# Critical packages: cannot be activated without a reboot.
# Covers: core C library, init system, device manager, IPC bus, PAM stack.
check_critical_reboot_needed() {
    # Debian/Ubuntu: parse reboot-required.pkgs for critical non-kernel entries
    if [ -f /var/run/reboot-required.pkgs ]; then
        if grep -qE '^(libc6|systemd|udev|dbus|libpam)' /var/run/reboot-required.pkgs 2>/dev/null; then
            return 0
        fi
    fi

    # RHEL/Fedora: needs-restarting -r exits 1 when a reboot is needed
    if [ "$DISTRO_FAMILY" = "redhat" ] && command -v needs-restarting &>/dev/null; then
        if ! needs-restarting -r &>/dev/null; then
            return 0
        fi
    fi

    # Fallback for all distros: processes holding stale mappings for critical libs
    local stale
    stale=$(get_stale_processes | grep -E '^(systemd|dbus-daemon|udevd|sshd|init)$' || true)
    if [ -n "$stale" ]; then
        return 0
    fi

    return 1
}

# Recommended packages: running processes use the old version but a restart
# of individual services is an acceptable alternative to a full reboot.
check_recommended_reboot_needed() {
    # Debian/Ubuntu: check reboot-required.pkgs for TLS/crypto libraries
    if [ -f /var/run/reboot-required.pkgs ]; then
        if grep -qE '^(libssl|openssl|libgnutls|libcrypto)' /var/run/reboot-required.pkgs 2>/dev/null; then
            return 0
        fi
    fi

    # Fallback: any process holding a deleted libssl/libcrypto/libgnutls mapping.
    # The parentheses are escaped so the literal "(deleted)" tag is matched.
    local stale
    stale=$(find /proc -maxdepth 2 -name maps -readable 2>/dev/null \
        | xargs grep -lE 'lib(ssl|crypto|gnutls)[^/]*[[:space:]]\(deleted\)' 2>/dev/null \
        | awk -F/ '{print $3}' | sort -u | head -1 || true)
    if [ -n "$stale" ]; then
        return 0
    fi

    return 1
}

offer_reboot() {
    local kernel_reboot=false
    local critical_reboot=false
    local recommended_reboot=false

    check_kernel_reboot_needed  && kernel_reboot=true   || true
    check_critical_reboot_needed && critical_reboot=true || true
    check_recommended_reboot_needed && recommended_reboot=true || true

    # ── Required reboot ──────────────────────────────────────────────────────
    if [ "$kernel_reboot" = true ] || [ "$critical_reboot" = true ]; then
        echo ""
        print_warning "Reboot required to complete updates"
        echo ""

        if [ "$kernel_reboot" = true ]; then
            local kernel_pkgs=""
            if [ -f /var/run/reboot-required.pkgs ]; then
                kernel_pkgs=$(grep -E '^(linux-image|linux-modules)' /var/run/reboot-required.pkgs 2>/dev/null || true)
            fi
            if [ -n "$kernel_pkgs" ]; then
                echo "  Kernel packages updated:"
                echo "$kernel_pkgs" | sed 's/^/    - /'
            else
                echo "  Kernel: installed version differs from running kernel"
            fi
        fi

        if [ "$critical_reboot" = true ]; then
            echo "  Critical system libraries/services updated:"

            # Show named packages from reboot-required.pkgs when available
            if [ -f /var/run/reboot-required.pkgs ]; then
                local critical_pkgs
                critical_pkgs=$(grep -E '^(libc6|systemd|udev|dbus|libpam)' /var/run/reboot-required.pkgs 2>/dev/null || true)
                if [ -n "$critical_pkgs" ]; then
                    echo "$critical_pkgs" | sed 's/^/    - /'
                fi
            fi

            # Show stale process names detected via /proc maps
            local stale_critical
            stale_critical=$(get_stale_processes | grep -E '^(systemd|dbus-daemon|udevd|sshd|init)$' || true)
            if [ -n "$stale_critical" ]; then
                echo "  Processes running against replaced libraries:"
                echo "$stale_critical" | sed 's/^/    - /'
            fi

            # RHEL/Fedora: show needs-restarting output if available
            if [ "$DISTRO_FAMILY" = "redhat" ] && command -v needs-restarting &>/dev/null; then
                local nr_output
                nr_output=$(needs-restarting -r 2>&1 || true)
                if [ -n "$nr_output" ]; then
                    echo "  needs-restarting:"
                    echo "$nr_output" | sed 's/^/    /'
                fi
            fi
        fi

        echo ""
        log_action "Reboot required: kernel=$kernel_reboot critical=$critical_reboot"
        read -p "Reboot now? (Y/n): " response
        case "${response,,}" in
            n|no)
                print_status "Reboot postponed. Please reboot manually when convenient."
                log_action "User postponed required reboot"
                ;;
            *)
                print_status "Rebooting system in 5 seconds..."
                log_action "System reboot initiated by user"
                sleep 5
                reboot
                ;;
        esac
        return
    fi

    # ── Recommended reboot (only shown when no required reboot) ──────────────
    if [ "$recommended_reboot" = true ]; then
        echo ""
        print_info "Reboot recommended (non-critical)"
        echo ""

        if [ -f /var/run/reboot-required.pkgs ]; then
            local rec_pkgs
            rec_pkgs=$(grep -E '^(libssl|openssl|libgnutls|libcrypto)' /var/run/reboot-required.pkgs 2>/dev/null || true)
            if [ -n "$rec_pkgs" ]; then
                echo "  Packages that benefit from a reboot:"
                echo "$rec_pkgs" | sed 's/^/    - /'
            fi
        else
            echo "  TLS/crypto libraries were updated; running processes use the old versions."
        fi

        echo "  Affected services can alternatively be restarted individually."
        echo ""
        log_action "Reboot recommended: libssl/crypto libraries updated"
        read -p "Reboot now? (Y/n/skip): " response
        case "${response,,}" in
            n|no|s|skip)
                print_status "Reboot skipped. Consider restarting affected services."
                log_action "User skipped recommended reboot"
                ;;
            *)
                print_status "Rebooting system in 5 seconds..."
                log_action "System reboot initiated by user (recommended)"
                sleep 5
                reboot
                ;;
        esac
    fi
}

################################################################################
# Swizzin Functions (Debian/Ubuntu only)
################################################################################

detect_swizzin() {
    [ "$DISTRO_FAMILY" = "debian" ] || return 0
    if [ -f "/install/.swizzin.lock" ] || [ -d "$SWIZZIN_DIR" ]; then
        SWIZZIN_DETECTED=true
        # Use box's real location, not a link to it. swizzin reaches it
        # through /usr/local/bin/swizzin, which is only on PATH in root's
        # .bashrc and sudo's secure_path, so the @reboot cron job never
        # finds it there.
        if [ -f "$SWIZZIN_DIR/scripts/box" ]; then
            SWIZZIN_PATH="$SWIZZIN_DIR/scripts/box"
        elif command -v box &> /dev/null; then
            # Unusual install: resolve any link to the real file
            SWIZZIN_PATH=$(readlink -f "$(command -v box)")
        fi
    fi
    return 0
}

prompt_enable_swizzin() {
    echo ""
    print_warning "Swizzin installation detected!"
    echo ""
    read -p "Would you like to enable swizzin update support and upgrade protection? (Y/n): " response

    case "${response,,}" in
        n|no)
            # Stop asking on every run; the user can switch it on in the config.
            SWIZZIN_SUPPORT=false
            SWIZZIN_DETECT=false
            print_status "Swizzin support disabled. Enable it later by setting SWIZZIN_SUPPORT=true and SWIZZIN_DETECT=true in $CONFIG_DIR/config"
            ;;
        *)
            SWIZZIN_SUPPORT=true
            SWIZZIN_DETECT=true
            print_success "Swizzin support enabled!"
            ;;
    esac

    save_config
}

# cron must exist both as /etc/cron.d and as a daemon for @reboot to fire.
cron_available() {
    [ -d /etc/cron.d ] || return 1
    if [ -x /usr/sbin/cron ] || command -v cron &> /dev/null || command -v crond &> /dev/null; then
        return 0
    fi
    return 1
}

clear_swizzin_pending() {
    rm -f "$SWIZZIN_FLAG" "$SWIZZIN_CRON" "$SWIZZIN_PROFILE"
}

record_swizzin_result() {
    mkdir -p "$CONFIG_DIR"
    printf '%s|%s|%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2" > "$SWIZZIN_RESULT"
    chmod 644 "$SWIZZIN_RESULT" 2>/dev/null || true
}

# Shown once at the start of the next interactive run, then cleared.
show_swizzin_result() {
    [ -f "$SWIZZIN_RESULT" ] || return 0
    local when status detail
    IFS='|' read -r when status detail < "$SWIZZIN_RESULT" || true
    echo ""
    case "$status" in
        success) print_success "Post-reboot swizzin update ran at $when: $detail" ;;
        waiting) print_warning "Post-reboot swizzin update at $when: $detail" ;;
        *)       print_error "Post-reboot swizzin update at $when: $detail" ;;
    esac
    [ "$status" = "success" ] || print_info "Details are in $LOG_FILE (linup --log)"
    rm -f "$SWIZZIN_RESULT"
}

# Runs `box update` under a lock so the cron job, a manual run and the login
# prompt can never run two swizzin updates at once.
#   $1 = "interactive"  output to the terminal
#   $1 = "quiet"        output appended to the log (cron, no terminal)
run_box_update() {
    local mode="$1"
    local rc=0

    if command -v flock &> /dev/null; then
        mkdir -p "$(dirname "$SWIZZIN_LOCK")" 2>/dev/null || true
        exec 9>"$SWIZZIN_LOCK"
        if ! flock -n 9; then
            print_warning "Another swizzin update is already running"
            return 1
        fi
    fi

    log_action "swizzin: running $SWIZZIN_PATH update ($mode)"
    if [ "$mode" = "quiet" ]; then
        local tmo=()
        command -v timeout &> /dev/null && tmo=(timeout 2h)
        local out
        out=$(mktemp)
        echo "----- box update output -----" >> "$LOG_FILE"
        # No terminal at boot: stdin from /dev/null so nothing can wait for
        # input. Output goes to the log line by line (so 'tail -f' shows
        # progress) with colour codes stripped, and to a scratch copy that is
        # checked for apt lock errors afterwards.
        TERM="${TERM:-xterm}" "${tmo[@]}" "$SWIZZIN_PATH" update < /dev/null 2>&1 \
            | tee "$out" | sed -u 's/\x1b\[[0-9;]*[A-Za-z]//g' >> "$LOG_FILE"
        rc=${PIPESTATUS[0]}
        echo "----- end of box update output (exit $rc) -----" >> "$LOG_FILE"
        if [ "$rc" -ne 0 ] && grep -qiE 'could not get lock|unable to acquire the dpkg frontend lock|is another process using it' "$out"; then
            BOX_LOCK_FAILURE=true
        fi
        rm -f "$out"
    else
        "$SWIZZIN_PATH" update || rc=$?
    fi

    if command -v flock &> /dev/null; then
        flock -u 9 2>/dev/null || true
    fi
    return $rc
}

# Arm the post-reboot update: a flag plus a one-shot @reboot cron job.
create_swizzin_update_service() {
    mkdir -p "$CONFIG_DIR"
    date '+%Y-%m-%d %H:%M:%S' > "$SWIZZIN_FLAG"
    chmod 644 "$SWIZZIN_FLAG"
    rm -f "$SWIZZIN_RESULT"

    if cron_available; then
        local tmp
        tmp=$(mktemp)
        cat > "$tmp" << EOF
# linup: one-shot swizzin update after a kernel reboot.
# Created $(date '+%Y-%m-%d %H:%M:%S'). linup deletes this file once the update
# has run; it is safe to delete by hand to cancel the update.
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
HOME=/root
@reboot root /usr/local/bin/linup --swizzin-update --after-reboot >/dev/null 2>&1
EOF
        install -m 644 -o root -g root "$tmp" "$SWIZZIN_CRON"
        rm -f "$tmp"
        # The cron job replaces the login prompt; never arm both.
        rm -f "$SWIZZIN_PROFILE"
        ensure_swizzin_motd

        print_success "swizzin will be updated automatically when the server comes back up"
        print_info "It starts once boot has finished; the SSH login message shows its progress and result"
        log_action "Scheduled post-reboot swizzin update via $SWIZZIN_CRON"
    else
        create_swizzin_login_prompt
        print_warning "cron is not installed, so linup will ask at your next ssh or console login instead"
        print_info "Install cron (apt install cron) to have the update run automatically"
    fi
}

# True while apt/dpkg or an actual unattended-upgrades run is working. Do not
# match the process name "unattended-upgr": Ubuntu keeps the
# unattended-upgrade-shutdown helper running permanently under that name.
apt_busy() {
    if command -v fuser &> /dev/null; then
        fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock > /dev/null 2>&1 && return 0
    fi
    pgrep -x 'apt|apt-get|aptitude|dpkg' > /dev/null 2>&1 && return 0
    pgrep -f '^/usr/bin/python3 /usr/bin/unattended-upgrade( |$)' > /dev/null 2>&1 && return 0
    return 1
}

# Install/refresh the login message. Debian and Ubuntu both run
# /etc/update-motd.d through pam_motd at SSH and console logins.
ensure_swizzin_motd() {
    [ -d /etc/update-motd.d ] || return 0
    local tmp
    tmp=$(mktemp)
    cat > "$tmp" << 'MOTD_EOF'
#!/bin/sh
# linup: Status of the post-reboot swizzin update, shown at SSH and console
# login by pam_motd. It only reads a few small files: It never runs or waits
# for anything, so it cannot slow down or block a login. Installed by linup;
# removed by 'linup --remove'.

flag=/etc/linup/swizzin-update-pending
cron=/etc/cron.d/linup-swizzin-update
result=/etc/linup/swizzin-update-result
running=/run/linup-swizzin-update.running

# 1. Update in progress (the marker names a live linup process)
if [ -r "$running" ]; then
    pid=""; since=""
    read -r pid since < "$running" 2>/dev/null || true
    if [ -n "$pid" ] && [ -r "/proc/$pid/cmdline" ] && tr '\0' ' ' < "/proc/$pid/cmdline" | grep -q 'swizzin-update'; then
        printf '\n'
        printf ' linup: A swizzin update has been running since %s, after the reboot.\n' "$since"
        printf '        Please let it finish before using box or apt.\n'
        printf '        Follow it with: sudo tail -f /var/log/linup.log\n'
        printf '\n'
        exit 0
    fi
fi

# 2. Scheduled. If the flag predates this boot, the job is about to start.
if [ -f "$flag" ] && [ -f "$cron" ]; then
    boot=$(awk '/^btime/ {print $2}' /proc/stat 2>/dev/null)
    armed=$(stat -c %Y "$flag" 2>/dev/null)
    printf '\n'
    if [ -n "$boot" ] && [ -n "$armed" ] && [ "$armed" -lt "$boot" ]; then
        printf ' linup: A swizzin update will start shortly, once the server has finished booting.\n'
    else
        printf ' linup: A swizzin update is scheduled to run automatically after the next reboot.\n'
    fi
    printf '\n'
    exit 0
fi

# 3. Outcome of the last post-reboot update. Success is shown for a day;
#    anything else stays until the next 'sudo linup' clears it.
if [ -r "$result" ]; then
    when=""; status=""; detail=""
    IFS='|' read -r when status detail < "$result" 2>/dev/null || true
    case "$status" in
        success)
            if [ -n "$(find "$result" -mmin -1440 2>/dev/null)" ]; then
                printf '\n linup: The post-reboot swizzin update succeeded (%s).\n\n' "$when"
            fi
            ;;
        failed)
            printf '\n linup: The post-reboot swizzin update FAILED (%s).\n' "$when"
            printf '        %s\n' "$detail"
            printf '        Details: linup --log. This notice clears on the next sudo linup.\n\n'
            ;;
        waiting)
            printf '\n linup: The post-reboot swizzin update was postponed (%s).\n' "$when"
            printf '        %s\n\n' "$detail"
            ;;
    esac
fi
exit 0
MOTD_EOF
    install -m 755 -o root -g root "$tmp" "$SWIZZIN_MOTD"
    rm -f "$tmp"
}

# Wait until systemd says boot has finished (every unit started or failed),
# then let things settle. cron starts early in boot, long before swizzin's own
# services (nginx, php-fpm, the apps) are up, and box update restarts them.
wait_for_boot() {
    if command -v systemctl &> /dev/null && [ -d /run/systemd/system ]; then
        local ver
        ver=$(systemctl --version 2>/dev/null | awk 'NR==1 {print $2}')
        if [ -n "$ver" ] && [ "$ver" -ge 240 ] 2> /dev/null; then
            local state="" rc=0
            # "degraded" (some unit failed) also counts as finished. Capped so a
            # unit that never finishes starting cannot block the update.
            state=$(timeout 300 systemctl is-system-running --wait 2> /dev/null) || rc=$?
            if [ "$rc" -eq 124 ]; then
                log_action "Post-reboot swizzin update: boot still not finished after 5 minutes; continuing"
            else
                log_action "Post-reboot swizzin update: boot finished (system state: ${state:-unknown})"
            fi
        else
            log_action "Post-reboot swizzin update: systemd ${ver:-unknown} cannot report boot completion; using a fixed delay"
            sleep 180
        fi
    fi
    sleep "$SWIZZIN_BOOT_SETTLE"
}

# Wait for apt/dpkg to go idle, up to $1 seconds. Returns 1 on timeout.
wait_for_apt() {
    local limit="$1" waited=0
    while apt_busy; do
        if [ "$waited" -ge "$limit" ]; then
            log_action "Post-reboot swizzin update: apt still busy after $((limit / 60)) minutes; continuing anyway"
            return 1
        fi
        sleep 10
        waited=$((waited + 10))
    done
    return 0
}

# `linup --swizzin-update --after-reboot`, run by the @reboot cron job. No
# terminal and no prompts: Everything goes to the log, the result file and
# the login message.
swizzin_after_reboot() {
    if [ ! -f "$SWIZZIN_FLAG" ]; then
        rm -f "$SWIZZIN_CRON"
        exit 0
    fi

    # From this moment the login message says an update is in progress.
    echo "$$ $(date '+%Y-%m-%d %H:%M')" > "$SWIZZIN_RUNNING"
    trap 'rm -f "$SWIZZIN_RUNNING"' EXIT
    ensure_swizzin_motd

    log_action "===== Post-reboot swizzin update started ====="
    detect_distro
    detect_package_manager || true
    detect_swizzin

    if [ "$SWIZZIN_DETECTED" = false ] || [ -z "$SWIZZIN_PATH" ]; then
        log_action "Post-reboot swizzin update: swizzin or the box command was not found; cancelled"
        record_swizzin_result "failed" "Swizzin's box command was not found, so the update was cancelled."
        clear_swizzin_pending
        exit 1
    fi

    # Booted into the old kernel (or another kernel was installed meanwhile):
    # keep the job for the next boot rather than updating under it.
    if check_kernel_reboot_needed; then
        log_action "Post-reboot swizzin update: a kernel reboot is still pending; will try again at next boot"
        record_swizzin_result "waiting" "A kernel reboot is still pending, so it will try again at the next boot."
        exit 0
    fi

    # 1. Let the boot finish and settle.
    wait_for_boot

    # 2. Network, up to 5 more minutes (swizzin updates pull from GitHub).
    local waited=0
    until getent hosts github.com > /dev/null 2>&1; do
        if [ "$waited" -ge 300 ]; then
            log_action "Post-reboot swizzin update: no network; will try again at next boot"
            record_swizzin_result "waiting" "The network was not up after booting, so it will try again at the next boot."
            exit 1
        fi
        sleep 5
        waited=$((waited + 5))
    done

    # 3. apt-daily / unattended-upgrades often run right after boot (their
    #    timers catch up on runs missed while the server was down), and box
    #    update uses apt. Wait up to 10 minutes for them to finish.
    wait_for_apt 600 || true

    # 4. Update. If apt was grabbed by something else mid-update, wait for it
    #    and retry once rather than give up.
    local rc=0
    BOX_LOCK_FAILURE=false
    run_box_update quiet || rc=$?
    if [ "$rc" -ne 0 ] && { [ "$BOX_LOCK_FAILURE" = true ] || apt_busy; }; then
        log_action "Post-reboot swizzin update: apt was busy (exit $rc); waiting for it and retrying once"
        wait_for_apt 600 || true
        rc=0
        BOX_LOCK_FAILURE=false
        run_box_update quiet || rc=$?
    fi

    if [ "$rc" -eq 0 ]; then
        log_action "Post-reboot swizzin update completed"
        record_swizzin_result "success" "Swizzin was updated successfully."
    else
        log_action "Post-reboot swizzin update failed (exit $rc)"
        record_swizzin_result "failed" "box update exited with code $rc. Retry with: sudo linup --swizzin-update"
    fi
    # One run per kernel reboot, success or not, so a broken update can't
    # rerun on every boot.
    clear_swizzin_pending
    log_action "===== Post-reboot swizzin update finished ====="
    exit 0
}

# `linup --swizzin-update`: update swizzin on its own, interactively.
swizzin_update_now() {
    if [ "$EUID" -ne 0 ]; then
        print_error "Updating swizzin requires root privileges (sudo linup --swizzin-update)"
        exit 1
    fi
    detect_distro
    detect_package_manager || true
    detect_swizzin
    if [ "$SWIZZIN_DETECTED" = false ] || [ -z "$SWIZZIN_PATH" ]; then
        print_error "swizzin was not found on this system"
        exit 1
    fi
    log_action "===== Linup swizzin-only update started ====="
    # An explicit request: run even if support is switched off in the config.
    SWIZZIN_SUPPORT=true
    handle_swizzin_update
    log_action "===== Linup swizzin-only update completed ====="
    exit 0
}

handle_swizzin_update() {
    if [ "$SWIZZIN_SUPPORT" = false ] || [ "$SWIZZIN_DETECTED" = false ] || [ -z "$SWIZZIN_PATH" ]; then
        return
    fi

    echo ""
    print_header "Swizzin Update"

    if check_kernel_reboot_needed; then
        print_warning "Kernel update detected - reboot pending"
        print_warning "It is not safe to update swizzin with a pending kernel reboot"
        echo ""
        read -p "Update swizzin automatically after the reboot? (Y/n): " response

        case "${response,,}" in
            n|no)
                print_status "swizzin will not be updated after the reboot (run 'sudo linup --swizzin-update' later)"
                log_action "User declined swizzin post-reboot update"
                ;;
            *)
                create_swizzin_update_service
                ;;
        esac
    else
        print_status "Updating swizzin..."
        if run_box_update interactive; then
            print_success "Swizzin updated successfully"
            # Nothing left to do after a reboot, and any older failure notice
            # is now out of date.
            clear_swizzin_pending
            rm -f "$SWIZZIN_RESULT"
        else
            print_error "Swizzin update failed"
        fi
    fi
}

create_swizzin_login_prompt() {
    local profile_script="$SWIZZIN_PROFILE"

    # Fallback only (no cron). The profile.d script is sourced by login shells,
    # so it only appears for ssh or console logins, not desktop terminals,
    # tmux, screen or zsh.
    cat > "$profile_script" << 'EOF'
# Prompt for the pending swizzin update on login after a kernel reboot.
#
# This file is *sourced* by the login shell, so it must never call exit (that
# would kill the user's session) and must not leak variables. Everything lives
# in one function that is unset again immediately afterwards. Keep it POSIX:
# /etc/profile.d is also sourced by dash and zsh login shells, so no `read -p`.

__linup_swizzin_update_prompt() {
    flag_file="/etc/linup/swizzin-update-pending"
    [ -f "$flag_file" ] || return 0

    # Interactive terminal only. Without this an `ssh host cmd`, scp or rsync
    # session could source this file and block forever on the read below.
    case "$-" in
        *i*) ;;
        *) return 0 ;;
    esac
    [ -t 0 ] && [ -t 1 ] || return 0

    # box's real location (a normal user's PATH does not include it)
    box_path="/etc/swizzin/scripts/box"
    if [ ! -x "$box_path" ]; then
        box_path=$(command -v box 2>/dev/null)
        [ -n "$box_path" ] && box_path=$(readlink -f "$box_path")
    fi
    [ -n "$box_path" ] && [ -x "$box_path" ] || return 0

    # Decide how the update will be run: directly as root, or via sudo.
    #
    # Do NOT gate on `sudo -n true`. The linup sudoers rule is scoped to the
    # bare `linup` command, so a perfectly capable admin still fails a -n probe
    # and the whole update would be skipped in silence. Fall back to group
    # membership and let sudo itself ask for the password if it wants one.
    uid=$(id -u 2>/dev/null) || return 0
    runner=""
    if [ "$uid" -eq 0 ]; then
        runner="direct"
    elif command -v sudo >/dev/null 2>&1; then
        if sudo -n true 2>/dev/null; then
            runner="sudo"
        else
            case " $(id -nG 2>/dev/null) " in
                *" sudo "*|*" wheel "*|*" admin "*) runner="sudo" ;;
            esac
        fi
    fi
    [ -n "$runner" ] || return 0

    printf '\n'
    printf '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n'
    printf '  linup: swizzin update pending from kernel reboot\n'
    printf '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n'
    printf '\n'
    printf '  [Y] run the swizzin update now\n'
    printf '  [N] no, do not ask again for this reboot\n'
    printf '  [R] remind me again on my next login\n'
    printf '\n'

    # Re-ask on unrecognised input rather than picking a default for the user:
    # N and R differ in whether the flag survives, so a typo must not decide it.
    # Bail out to R after a few tries so a stuck terminal cannot trap the login.
    response=""
    attempt=0
    while [ "$attempt" -lt 3 ]; do
        attempt=$((attempt + 1))
        printf 'Run swizzin update now? (Y/n/r): '
        if ! read -r response; then
            # EOF on stdin - treat as remind-later, leave the flag in place
            response="r"
            printf '\n'
            break
        fi
        case "$response" in
            ""|[Yy]|[Yy][Ee][Ss]|[Nn]|[Nn][Oo]|[Rr]|[Rr][Ee][Mm][Ii][Nn][Dd])
                break
                ;;
            *)
                printf "  Please answer Y, N or R.\n"
                response="r"
                ;;
        esac
    done

    case "$response" in
        [Rr]|[Rr][Ee][Mm][Ii][Nn][Dd])
            # Leave the flag in place: the prompt returns on the next login,
            # whether that is a console tty, an ssh session or after a reboot.
            printf '\nWill ask again on your next login. Run it any time with: sudo box update\n\n'
            unset flag_file box_path uid runner response attempt
            return 0
            ;;
        [Nn]|[Nn][Oo])
            # Clear the flag: no further prompts until the next kernel reboot
            # arms a new one.
            if [ "$runner" = "direct" ]; then
                rm -f "$flag_file"
            else
                sudo rm -f "$flag_file"
            fi
            printf '\nSkipped. Run it later with: sudo box update\n\n'
            unset flag_file box_path uid runner response attempt
            return 0
            ;;
    esac

    printf '\n'
    # The flag is cleared in the same elevated call that runs the update, so
    # there is at most one password prompt and an interrupted update cannot
    # loop on every subsequent login.
    if [ "$runner" = "direct" ]; then
        rm -f "$flag_file"
        "$box_path" update
    else
        sudo sh -c 'rm -f "$1"; shift; exec "$@"' _ "$flag_file" "$box_path" update
    fi
    rc=$?

    printf '\n'
    if [ "$rc" -eq 0 ]; then
        printf '  Swizzin update complete\n'
    else
        printf '  Swizzin update failed (exit %s) - retry with: sudo box update\n' "$rc"
    fi
    printf '\n'

    unset flag_file box_path uid runner response attempt rc
    return 0
}

__linup_swizzin_update_prompt
unset -f __linup_swizzin_update_prompt
EOF

    chown root:root "$profile_script"
    chmod 644 "$profile_script"

    log_action "Created swizzin post-reboot profile.d update prompt (no cron)"
}

prompt_swizzin_update() {
    if [ "$SWIZZIN_SUPPORT" = false ] || [ "$SWIZZIN_DETECTED" = false ]; then
        return
    fi

    echo ""
    read -p "Do you want to check for and apply swizzin upgrades? (Y/n): " user_response

    case "${user_response,,}" in
        n|no)
            echo "Skipping swizzin update."
            log_action "User skipped swizzin update"
            ;;
        *)
            handle_swizzin_update
            ;;
    esac
}

################################################################################
# Package Name Extraction Functions
################################################################################

extract_package_name() {
    local pkg_line="$1"
    local pkg_name=""

    case "$PKG_MANAGER" in
        apt)
            # Format: package/suite version arch [upgradable from: oldversion]
            pkg_name=$(echo "$pkg_line" | cut -d'/' -f1)
            ;;
        dnf|yum)
            # Format: package.arch version repo
            pkg_name=$(echo "$pkg_line" | awk '{print $1}')
            ;;
        pacman)
            # Format: package oldversion -> newversion
            pkg_name=$(echo "$pkg_line" | awk '{print $1}')
            ;;
        zypper)
            # Format varies, typically: package | version | arch | vendor
            pkg_name=$(echo "$pkg_line" | awk '{print $1}' | tr -d '|' | xargs)
            ;;
        apk)
            # Format: package-oldversion < newversion
            pkg_name=$(echo "$pkg_line" | awk '{print $1}' | sed 's/-[0-9].*//')
            ;;
        xbps)
            # Format: package-version
            pkg_name=$(echo "$pkg_line" | awk '{print $1}' | sed 's/-[0-9].*//')
            ;;
        emerge)
            # Format: [ebuild...] category/package-version
            pkg_name=$(echo "$pkg_line" | grep -oP '[\w-]+/[\w-]+' | cut -d'/' -f2 | sed 's/-[0-9].*//')
            ;;
        *)
            pkg_name=$(echo "$pkg_line" | awk '{print $1}')
            ;;
    esac

    echo "$pkg_name"
}

################################################################################
# Main Update Functions
################################################################################

check_updates() {
    echo ""
    read -p "Do you want to list current updates? (Y/n): " check_updates

    case "${check_updates,,}" in
        n|no)
            echo "Skipping update check."
            log_action "User skipped update check"
            return 1
            ;;
        *)
            print_status "Checking for updates..."
            eval $PKG_UPDATE_CMD > /dev/null 2>&1 || true

            # Capture upgradable packages
            mapfile -t UPDATES < <(eval $PKG_LIST_CMD 2>/dev/null || true)

            if [ ${#UPDATES[@]} -eq 0 ]; then
                print_success "No updates available"
                log_action "No updates available"
                return 1
            fi

            echo ""
            if [ "$PKG_MANAGER" = "apt" ]; then
                echo "Available updates (excluding phased):"
            else
                echo "Available updates:"
            fi
            echo ""

            for i in "${!UPDATES[@]}"; do
                printf "%3d) %s\n" $((i+1)) "${UPDATES[$i]}"
            done

            log_action "Found ${#UPDATES[@]} updates available"
            return 0
            ;;
    esac
}

apply_updates() {
    # Only offer to apply updates if there are updates available
    if [ ${#UPDATES[@]} -eq 0 ]; then
        return
    fi

    echo ""
    read -p "Do you want to apply updates? (A)ll/(S)pecific number/(N)o: " upgrade_prompt

    case "${upgrade_prompt,,}" in
        n|no)
            echo "Upgrade cancelled."
            log_action "User cancelled upgrade"
            ;;
        s|specific)
            read -p "Enter update number to install: " update_num
            if [[ "$update_num" =~ ^[0-9]+$ ]] && [ "$update_num" -ge 1 ] && [ "$update_num" -le ${#UPDATES[@]} ]; then
                local pkg_line="${UPDATES[$((update_num-1))]}"
                local pkg_name
                pkg_name=$(extract_package_name "$pkg_line")
                if [ -z "$pkg_name" ]; then
                    print_error "Could not read a package name from: $pkg_line"
                    return
                fi
                print_status "Installing $pkg_name (upgrade only)..."
                # No eval: the package name comes from repository output and is
                # passed as a single argument, never re-parsed by the shell.
                $PKG_UPGRADE_SINGLE_CMD "$pkg_name"
                print_success "Update applied successfully"
                log_action "Installed specific package: $pkg_name (upgrade-only mode)"
            else
                print_error "Invalid update number"
                log_action "Invalid update number entered: $update_num"
            fi
            ;;
        *)
            if [ "$PKG_MANAGER" = "apt" ]; then
                print_status "Applying all updates (excluding phased)..."
            else
                print_status "Applying all updates..."
            fi
            $PKG_UPGRADE_CMD
            print_success "All updates applied successfully"
            log_action "Applied all available updates"
            ;;
    esac
}

run_autoremove() {
    # Check if autoremove is applicable
    case "$PKG_MANAGER" in
        apt)
            local autoremove_check=$(apt autoremove --dry-run 2>/dev/null | grep -c "^Remv" || true)
            if [ "$autoremove_check" -eq 0 ]; then
                log_action "No packages to autoremove"
                return
            fi
            ;;
        pacman)
            if ! pacman -Qtdq &> /dev/null; then
                log_action "No orphaned packages"
                return
            fi
            ;;
    esac

    echo ""
    read -p "Do you want to run package cleanup/autoremove? (Y/n): " autoremove_choice

    case "${autoremove_choice,,}" in
        n|no)
            echo "Package cleanup not selected."
            log_action "User skipped autoremove"
            ;;
        *)
            print_status "Removing unnecessary packages..."
            eval $PKG_AUTOREMOVE_CMD 2>/dev/null || print_warning "Autoremove not applicable or failed"
            print_success "Cleanup completed"
            log_action "Autoremove completed"
            ;;
    esac
}

################################################################################
# Main Function
################################################################################

main() {
    # Check if running as root
    if [ "$EUID" -ne 0 ]; then
        print_error "This script must be run as root or with sudo"
        exit 1
    fi

    # Detect system
    detect_distro
    if ! detect_package_manager; then
        print_error "No supported package manager found on this system"
        echo "Run '$SCRIPT_NAME --compatibility' for more information"
        exit 1
    fi

    # Load configuration
    load_config

    # Detect swizzin if detection is enabled (Debian/Ubuntu only)
    if [ "$SWIZZIN_DETECT" = true ] || [ "$SWIZZIN_SUPPORT" = true ]; then
        detect_swizzin

        # If swizzin detected but support not enabled, prompt user
        if [ "$SWIZZIN_DETECTED" = true ] && [ "$SWIZZIN_SUPPORT" = false ]; then
            prompt_enable_swizzin
        fi
    fi

    # Initialize log
    log_action "===== Linup session started on $DISTRO_NAME using $PKG_MANAGER ====="

    # Welcome banner
    echo ""
    print_header "LinUp - Linux Updater v$SCRIPT_VERSION"
    print_status "Distribution: $DISTRO_NAME"
    print_status "Package Manager: $PKG_MANAGER"
    if [ "$SWIZZIN_SUPPORT" = true ] && [ "$SWIZZIN_DETECTED" = true ]; then
        print_status "swizzin: Update support enabled"
    fi

    # Report how the last post-reboot swizzin update went (shown once)
    show_swizzin_result
    echo ""

    # Run update sequence
    local updates_available=true
    if ! check_updates; then
        updates_available=false
    fi

    # Only offer to apply updates if there are updates
    if [ "$updates_available" = true ]; then
        apply_updates
    fi

    run_autoremove
    prompt_swizzin_update
    offer_reboot

    # Completion message
    echo ""
    print_header "Update Operations Completed"
    echo ""

    log_action "===== Linup session completed ====="
}

################################################################################
# Argument Parsing
################################################################################

case "${1,,}" in
    -h|--help)
        show_help
        ;;
    -v|--version)
        show_version
        ;;
    -l|--log)
        show_log
        ;;
    -c|--compatibility)
        check_compatibility
        ;;
    -u|--update)
        self_update
        ;;
    -s|--swizzin-update)
        if [ "${2,,}" = "--after-reboot" ]; then
            [ "$EUID" -eq 0 ] || { echo "Must be run as root"; exit 1; }
            swizzin_after_reboot
        else
            swizzin_update_now
        fi
        ;;
    -r|--remove)
        uninstall_linup
        ;;
    "")
        main
        ;;
    *)
        echo "Unknown option: $1"
        echo "Use --help for usage information"
        exit 1
        ;;
esac

exit 0
LINUP_SCRIPT_EOF

    # Write beside the target, then rename over it. A running linup (including
    # the one doing 'linup --update') keeps its old copy open, and a full disk
    # or interruption can never leave a half-written executable.
    elevate install -m 755 -o root -g root "$tmp" "$INSTALL_DIR/.linup.new"
    elevate mv -f "$INSTALL_DIR/.linup.new" "$INSTALL_DIR/linup"

    stop_spinner "success" "Linup executable created"
}

# Opt-in: allow `sudo linup` to run without a password prompt via a scoped
# /etc/sudoers.d rule. No password is ever stored on disk — sudo simply skips
# the prompt for this single command. Declined by default.
setup_passwordless_sudo() {
    local target_user="${SUDO_USER:-}"
    if [ -z "$target_user" ] || [ "$target_user" = "root" ]; then
        target_user=$(logname 2>/dev/null || true)
    fi
    if { [ -z "$target_user" ] || [ "$target_user" = "root" ]; } && [ "$EUID" -ne 0 ]; then
        target_user=$(id -un 2>/dev/null || true)
    fi

    echo ""
    print_info "Optional: passwordless sudo for linup"
    echo "  Adds a scoped rule so 'sudo linup' won't prompt for your password."
    echo "  Only the linup command is affected and no password is stored."
    echo ""

    if [ -z "$target_user" ] || [ "$target_user" = "root" ]; then
        print_warning "Could not determine a non-root user; skipping passwordless setup."
        return
    fi

    echo "  User to enable: $target_user"
    echo ""
    read -p "Enable passwordless sudo for linup? (y/N): " pw_resp
    case "${pw_resp,,}" in
        y|yes) ;;
        *)
            print_status "Passwordless sudo not enabled (you'll be prompted normally)."
            return
            ;;
    esac

    if ! command -v visudo &> /dev/null && ! elevate sh -c 'command -v visudo' &> /dev/null; then
        print_error "visudo not found; cannot safely install a sudoers rule. Skipped."
        return
    fi

    local sudoers_file="/etc/sudoers.d/linup"
    local binpath="$INSTALL_DIR/linup"
    local tmp
    new_tmp
    tmp="$NEW_TMP"

    # NOPASSWD scoped to the bare update run only: the trailing "" means sudo
    # grants passwordless ONLY for `sudo linup` with no arguments. Subcommands
    # like `sudo linup --log` / `--remove` still require a password, so the
    # passwordless grant can't be repurposed into other root actions.
    printf '%s ALL=(ALL) NOPASSWD: %s ""\n' "$target_user" "$binpath" > "$tmp"
    chmod 0440 "$tmp"

    # Validate syntax before placing it — a bad sudoers file can lock out sudo
    if elevate visudo -cf "$tmp" &> /dev/null; then
        elevate install -m 0440 -o root -g root "$tmp" "$sudoers_file"
        print_success "Passwordless sudo enabled for '$target_user' — bare 'sudo linup' only (via $sudoers_file)"
        print_warning "Anyone with this user's shell can now run 'sudo linup' as root without a password."
        print_info "Undo later with: sudo linup --remove  (or: sudo rm $sudoers_file)"
    else
        print_error "sudoers rule failed validation; nothing was installed (no changes made)."
    fi
}

# Upgrade migration: versions before 2.6 kept config under the invoking user's
# $HOME (~/cyberacq/software/linup) — a user-writable location. Config now
# lives in root-owned /etc/linup so the optional passwordless-sudo mode never
# trusts anything a non-root user can modify. This removes any leftover legacy
# copy from the user's home so nothing lingers in a user-writable path.
migrate_legacy_config() {
    local homes=() h uh seen="" migrated=false
    [ -n "$HOME" ] && homes+=("$HOME")
    if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
        uh=$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6)
        [ -n "$uh" ] && homes+=("$uh")
    fi
    homes+=("/root")

    for h in "${homes[@]}"; do
        case " $seen " in *" $h "*) continue ;; esac
        seen="$seen $h"
        local legacy="$h/cyberacq/software/linup"
        # Tested through elevate: a normal user cannot see inside /root.
        elevate test -e "$legacy" 2>/dev/null || continue

        # Remove linup's own legacy dir; prune the parents only if left empty so
        # unrelated files under ~/cyberacq are never touched.
        elevate rm -rf "$legacy"
        elevate rmdir "$h/cyberacq/software" 2>/dev/null || true
        elevate rmdir "$h/cyberacq" 2>/dev/null || true
        migrated=true
        print_success "Upgrade: removed legacy config from $legacy"
    done

    [ "$migrated" = true ] && print_info "Configuration now lives in $CONFIG_DIR (root-owned)."
    return 0
}

install_manpage() {
    start_spinner "Installing manual page..."
    sleep 1.0

    elevate mkdir -p "$MANPAGE_DIR"

    local tmp
    new_tmp
    tmp="$NEW_TMP"

    cat << 'MANPAGE_EOF' | gzip > "$tmp"
.TH linup 1 "December 2026" "Version 2.7.1" "User Commands"
.SH NAME
linup \- Linux Updater with multi-distro support and swizzin update support
.SH SYNOPSIS
.B linup
[\fIOPTIONS\fR]
.SH DESCRIPTION
.B linup
is a cross-distribution system update manager supporting multiple Linux distributions and package managers with intelligent update handling.
.PP
The script automatically detects your distribution and package manager, providing a unified interface for system updates across different Linux flavors.
.PP
On Debian and Ubuntu servers running swizzin, linup also detects swizzin, updates it, and holds that update back while a kernel reboot is pending.
.SH OPTIONS
.TP
.BR \-h ", " \-\-help
Display help message and exit
.TP
.BR \-v ", " \-\-version
Display version information and exit
.TP
.BR \-l ", " \-\-log
View the linup log file
.TP
.BR \-c ", " \-\-compatibility
Check system compatibility and show detected configuration, including swizzin status and any pending post-reboot swizzin update
.TP
.BR \-u ", " \-\-update
Update linup itself to the latest release on GitHub (requires root, and curl or wget). The download is checked against the SHA-256 checksum published by GitHub before it is run. Your configuration, log and passwordless-sudo rule are kept. Does nothing if linup is already up to date, and never installs an older version. System packages are not touched.
.TP
.BR \-s ", " \-\-swizzin\-update
Update swizzin on its own (Debian/Ubuntu with swizzin; requires root). If a kernel reboot is pending, offers to run the update automatically after the reboot instead. Works even when swizzin support is switched off in the configuration.
.TP
.BR \-s " " \-\-after\-reboot
Used by the one-shot cron job after a kernel reboot. Runs without a terminal, writes the update output to the log file and removes the cron job when done. Not meant to be run by hand.
.TP
.BR \-r ", " \-\-remove
Uninstall linup from the system
.SH SUPPORTED DISTRIBUTIONS
.TP
.B Debian Family
Ubuntu, Debian, Linux Mint, Pop!_OS, Elementary, Zorin (using apt with --only-upgrade). swizzin support is available on this family only.
.TP
.B Red Hat Family
Fedora, RHEL, CentOS, Rocky Linux, AlmaLinux (using dnf/yum with upgrade-only mode)
.TP
.B Arch Family
Arch Linux, Manjaro, EndeavourOS, Garuda (using pacman with targeted upgrades)
.TP
.B openSUSE
openSUSE, SLES (using zypper with update mode)
.TP
.B Alpine Linux
Alpine (using apk with upgrade mode)
.TP
.B Void Linux
Void (using xbps with upgrade mode)
.TP
.B Gentoo
Gentoo (using emerge with update mode)
.SH FEATURES
.TP
.B Automatic Detection
Detects your distribution and configures the appropriate package manager automatically
.TP
.B Interactive Updates with Selective Upgrades
Prompts for each operation with numbered package selection using upgrade-only modes
.TP
.B Tiered Reboot Management
Distinguishes between packages that require a reboot (kernel, libc6, systemd, udev,
dbus, libpam) and those where a reboot is merely recommended (libssl, openssl,
libgnutls). Each tier shows the responsible packages and prompts separately. The
recommended prompt offers a skip option with a reminder to restart affected
services individually.
.TP
.B Stale Library Detection
Uses /proc/*/maps to detect processes holding file descriptors to replaced shared
libraries, providing reboot guidance on distributions that lack a reboot-required
flag file (Arch, openSUSE, Alpine, Void, Gentoo), and on Debian/Ubuntu even after
/var/run/reboot-required has been cleared.
.TP
.B RHEL/Fedora Integration
Invokes needs-restarting(1) from dnf-utils when available for authoritative
reboot-required determination on Red Hat family systems.
.TP
.B Swizzin Detection (Debian/Ubuntu)
Automatically detects swizzin installations and prompts for update support enablement
.TP
.B Kernel Safety (Debian/Ubuntu)
Detects pending kernel updates and prevents unsafe swizzin updates, offering to prompt for the update after reboot
.TP
.B Post-Reboot swizzin Updates
Schedules a one-shot cron job that updates swizzin automatically when the server comes back up after a kernel reboot, whoever logs in and however
.TP
.B Package Cleanup
Intelligent autoremove that only prompts when cleanup is needed
.TP
.B Comprehensive Logging
All actions are logged to /var/log/linup.log for audit purposes
.SH WORKFLOW
.PP
The script follows this workflow:
.IP 1. 3
Detect distribution and package manager
.IP 2.
Optional: List available updates with numbers
.IP 3.
Apply system package updates (all or specific with upgrade-only mode)
.IP 4.
Run package cleanup/autoremove if needed
.IP 5.
Detect and update swizzin (if installed and enabled; Debian/Ubuntu only)
.IP 6.
Check for required reboot (kernel, libc6, systemd, dbus, udev, libpam, or
stale critical process mappings). If detected, prompt to reboot now.
.IP 7.
If no required reboot, check for recommended reboot (libssl, openssl,
libgnutls or stale crypto library mappings). If detected, prompt to reboot
or skip in favour of individual service restarts.
.SH KERNEL UPDATE HANDLING (SWIZZIN)
When swizzin support is enabled and a kernel update is waiting for a reboot:
.IP \(bu 2
The script warns that updating swizzin is unsafe
.IP \(bu
Offers to update swizzin automatically after the reboot
.IP \(bu
Creates the flag file /etc/linup/swizzin-update-pending and the one-shot cron job /etc/cron.d/linup-swizzin-update (@reboot, run as root)
.IP \(bu
At the next boot the cron job runs
.B linup --swizzin-update --after-reboot\fR,
which checks that the new kernel is running, then waits for boot to finish (systemctl is-system-running --wait, up to 5 minutes, plus 2 minutes to settle), for the network (up to 5 minutes) and for any running apt or unattended-upgrades (up to 10 minutes), and runs
.B box update
with its output written to /var/log/linup.log as it runs
.IP \(bu
If box update fails because apt was taken by another process, it waits for apt and retries once
.IP \(bu
A login message (/etc/update-motd.d/90-linup-swizzin) reports at every SSH or console login, whatever the shell, that an update is scheduled, starting, running, or how it ended
.IP \(bu
The cron job and flag are removed after one attempt, whether it succeeded or failed, so a failing update cannot rerun on every boot. If the server booted into the old kernel, or the network was not up, the job is kept for the next boot instead
.IP \(bu
The next
.B sudo linup
run shows whether the post-reboot update succeeded
.PP
If cron is not installed, linup falls back to a /etc/profile.d/ login prompt. That prompt only appears in interactive login shells (ssh or console logins) for root or users with sudo access, not in desktop terminals, tmux, screen or zsh. At that prompt, Y runs the update, N dismisses it until the next kernel reboot, and R leaves it pending so you are asked again at your next login.
.PP
To run the update by hand at any time:
.B sudo linup --swizzin-update
.SH REBOOT DETECTION
.PP
Reboot detection uses multiple sources depending on the distribution:
.TP
.B /var/run/reboot-required.pkgs
Debian/Ubuntu systems write package names here after updates. linup
parses this file to classify packages as requiring or merely recommending
a reboot. If the flag file exists without the package list, linup compares
the newest /boot/vmlinuz-* with the running kernel.
.TP
.B Installed kernel version
Compared with the running kernel using dpkg (Debian/Ubuntu) or rpm
(Red Hat family). On Arch, a missing /usr/lib/modules/<running kernel>
directory shows that a newer kernel is installed.
.TP
.B needs-restarting -r
On RHEL/Fedora systems with dnf-utils installed, this command provides
authoritative reboot-required status.
.TP
.B /proc/*/maps
All distributions: processes holding file descriptors to deleted (replaced)
shared library files are detected by scanning /proc/PID/maps for entries
marked (deleted). Critical process names (systemd, dbus-daemon, udevd, sshd)
trigger a required reboot warning; TLS library matches trigger a recommended
reboot warning.
.SH SWIZZIN DETECTION
On Debian and Ubuntu, the script detects swizzin by checking for:
.IP \(bu 2
/etc/swizzin directory
.IP \(bu
/install/.swizzin.lock file
.IP \(bu
the box command, at /etc/swizzin/scripts/box (its real location, not a link to it)
.PP
If swizzin is detected after installation, the user is prompted once to enable swizzin update support. Declining turns detection off; set SWIZZIN_SUPPORT=true and SWIZZIN_DETECT=true in /etc/linup/config to enable it later.
.SH EXAMPLES
.TP
Run the updater interactively:
.B sudo linup
.TP
Check system compatibility:
.B linup --compatibility
.TP
Update linup itself:
.B sudo linup --update
.TP
View the log file:
.B linup --log
.TP
View version:
.B linup --version
.TP
View this manual:
.B man linup
.SH FILES
.TP
.I /usr/local/bin/linup
Main executable
.TP
.I /etc/linup/config
System configuration file (root-owned, mode 0644). Parsed for the two boolean
keys SWIZZIN_SUPPORT and SWIZZIN_DETECT only; never executed/sourced. Ignored
if it is not owned by root.
.TP
.I /var/log/linup.log
Log file for all linup actions
.TP
.I /var/run/reboot-required
System reboot requirement flag (Debian/Ubuntu)
.TP
.I /var/run/reboot-required.pkgs
Packages that triggered the reboot requirement (Debian/Ubuntu)
.TP
.I /etc/swizzin
Swizzin installation directory
.TP
.I /etc/cron.d/linup-swizzin-update
One-shot @reboot cron job that runs the pending swizzin update after a kernel reboot. Removed once the update has run; delete it by hand to cancel the update.
.TP
.I /etc/linup/swizzin-update-pending
Flag file indicating a swizzin update is due after kernel reboot
.TP
.I /etc/linup/swizzin-update-result
Outcome of the last post-reboot swizzin update; shown and removed by the next
.B sudo linup
run
.TP
.I /etc/profile.d/linup-swizzin-update.sh
Fallback login prompt for the pending swizzin update, used only when cron is not installed
.TP
.I /run/lock/linup-swizzin.lock
Lock that stops two swizzin updates from running at once
.TP
.I /etc/update-motd.d/90-linup-swizzin
Login message showing the state of the post-reboot swizzin update. Only reads files; never runs or waits for anything
.TP
.I /run/linup-swizzin-update.running
Present while the post-reboot swizzin update is in progress
.TP
.I /etc/sudoers.d/linup
Optional passwordless-sudo rule (root:root, mode 0440). Created only if the
opt-in prompt is accepted at install time; scoped to the linup command so
.B sudo linup
runs without a password prompt. No password is stored. Removed by
.B linup --remove\fR.
.SH EXIT STATUS
.TP
.B 0
Success
.TP
.B 1
Error (not run as root, unsupported system, command failed, etc.)
.SH REQUIREMENTS
.IP \(bu 2
Must be run as root or with sudo for update operations
.IP \(bu
Supported Linux distribution
.IP \(bu
Compatible package manager
.IP \(bu
Optional: swizzin installation (Debian/Ubuntu)
.IP \(bu
Optional: curl or wget (for --update)
.SH AUTHOR
cyberacq - https://github.com/cyberacq/linup
.SH SEE ALSO
.BR apt (8),
.BR dnf (8),
.BR yum (8),
.BR pacman (8),
.BR zypper (8),
.BR apk (8),
.BR emerge (1),
.BR needs-restarting (1),
.BR cron (8),
.BR reboot (8)
MANPAGE_EOF

    elevate install -m 644 -o root -g root "$tmp" "$MANPAGE_DIR/linup.1.gz"

    if command -v mandb &> /dev/null; then
        elevate mandb -q 2>/dev/null || true
    fi

    stop_spinner "success" "Manual page installed"
}

################################################################################
# Main Installation
################################################################################

main() {
    # upgrade=true (--upgrade): no questions, keep config and sudoers rule
    local upgrade="${1:-false}"

    if [ "$upgrade" = true ] && [ ! -f "$INSTALL_DIR/linup" ]; then
        print_error "linup is not installed; run ./$INSTALLER_NAME without --upgrade"
        exit 1
    fi

    echo ""
    print_header "LinUp - Linux Updater - Installer v$INSTALLER_VERSION"
    echo ""

    # Detect distribution
    start_spinner "Detecting system configuration..."
    sleep 1.0
    detect_distro
    local swizzin_installed=false
    if detect_swizzin; then
        swizzin_installed=true
        stop_spinner "success" "System configuration detected (swizzin found)"
    else
        stop_spinner "success" "System configuration detected"
    fi

    echo ""
    print_info "Distribution: $DISTRO_NAME"
    print_info "Distribution Family: $DISTRO_FAMILY"
    print_info "Installation Directory: $INSTALL_DIR"
    print_info "Manpage Directory: $MANPAGE_DIR"
    echo ""

    # Detect elevation method
    if ! detect_elevation; then
        print_error "Cannot proceed without privilege elevation"
        exit 1
    fi

    if [ -n "$ELEVATION_CMD" ]; then
        print_info "Using '$ELEVATION_CMD' for privilege elevation"
        echo ""
        echo "You may be prompted for your password..."
        echo ""
        # Ask for the password now, before any spinner can draw over the prompt
        if [ "$ELEVATION_CMD" = "sudo" ]; then
            sudo -v || { print_error "Could not obtain sudo privileges"; exit 1; }
        fi
    else
        print_info "Running as root"
        echo ""
    fi

    # swizzin choices (Debian/Ubuntu only)
    local swizzin_support=false
    local swizzin_detect=false

    if [ "$upgrade" = true ]; then
        # Only used if there is no config to keep: linup then asks about
        # swizzin on its next run if it finds it.
        [ "$DISTRO_FAMILY" = "debian" ] && swizzin_detect=true
    elif [ "$swizzin_installed" = true ]; then
        print_warning "Swizzin installation detected!"
        echo ""
        read -p "Add swizzin update support and upgrade protection when kernel update is pending reboot? (Y/n): " swizzin_choice

        case "${swizzin_choice,,}" in
            n|no)
                swizzin_support=false
                swizzin_detect=false
                print_warning "Swizzin support disabled (not recommended)"
                echo "  Enable it later by setting SWIZZIN_SUPPORT=true and SWIZZIN_DETECT=true in $CONFIG_DIR/config"
                ;;
            *)
                swizzin_support=true
                swizzin_detect=true
                print_success "Swizzin support will be enabled"
                if ! cron_available; then
                    print_warning "cron is not installed: After a kernel reboot, linup will ask at your next ssh or console login instead of updating swizzin automatically"
                    echo "  Install cron (apt install cron) to have it run automatically"
                fi
                ;;
        esac
        echo ""
    elif [ "$DISTRO_FAMILY" = "debian" ]; then
        print_info "You're not currently a swizzin admin, but the Linux Updater is not just for swizzin admins!"
        echo "  All other features will work as expected."
        echo ""
        read -p "Continue to detect swizzin when linup is run? (Y/n): " detect_choice

        case "${detect_choice,,}" in
            n|no)
                swizzin_detect=false
                echo "Swizzin detection disabled"
                ;;
            *)
                swizzin_detect=true
                echo "Swizzin will be detected silently on each run"
                ;;
        esac
        echo ""
    fi

    # Create directories (config dir is root-owned under /etc)
    start_spinner "Creating directories..."
    sleep 1.0
    elevate mkdir -p "$CONFIG_DIR"
    elevate chown root:root "$CONFIG_DIR"
    elevate chmod 755 "$CONFIG_DIR"
    elevate touch "$LOG_FILE"
    elevate chmod 644 "$LOG_FILE"
    stop_spinner "success" "Directories created"

    # Remove any pre-2.6 config left in the user's home
    migrate_legacy_config

    # Install linup script
    install_linup_script

    # Install manpage
    install_manpage

    # Move a pending 2.6 post-reboot swizzin update to the cron job
    migrate_swizzin_post_reboot

    # Write configuration
    if [ "$upgrade" = true ] && [ -f "$CONFIG_DIR/config" ]; then
        print_success "Existing configuration kept"
    else
        start_spinner "Saving configuration..."
        sleep 1.0
        create_config "$swizzin_support" "$swizzin_detect"
        stop_spinner "success" "Configuration saved"
    fi

    if [ "$upgrade" = true ]; then
        echo ""
        print_success "linup v$INSTALLER_VERSION installed"
        return 0
    fi

    # Optional: passwordless sudo for linup (opt-in)
    setup_passwordless_sudo

    echo ""
    print_header "Installation Complete!"
    echo ""
    echo "Linup has been successfully installed to $INSTALL_DIR/linup"
    echo ""
    echo "Installation details:"
    echo "  Executable: $INSTALL_DIR/linup (root-owned, user-executable)"
    echo "  Manpage: $MANPAGE_DIR/linup.1.gz"
    echo "  Configuration: $CONFIG_DIR/config"
    echo "  Log file: $LOG_FILE"
    echo ""
    echo "Usage:"
    echo "  sudo linup              - Run the updater"
    echo "  linup --help            - Show help"
    echo "  linup --compatibility   - Check system compatibility"
    echo "  linup --log             - View log file"
    echo "  sudo linup --update     - Update linup itself"
    echo "  sudo linup --remove     - Uninstall linup"
    if [ "$swizzin_installed" = true ]; then
        echo "  sudo linup --swizzin-update - Update swizzin on its own"
    fi
    echo "  man linup               - Read the manual"
    echo ""

    # Show detected configuration
    print_info "Detected configuration:"
    echo "  Distribution: $DISTRO_NAME"
    echo "  Elevation method: ${ELEVATION_CMD:-root}"
    echo ""

    if [ "$swizzin_support" = true ]; then
        print_success "Swizzin update support and upgrade protection enabled"
    elif [ "$swizzin_detect" = true ]; then
        print_warning "Swizzin detection enabled - you'll be prompted if swizzin is found"
    fi

    echo ""
}

################################################################################
# Argument Parsing
################################################################################

case "$1" in
    -h|--help)
        show_help
        ;;
    -v|--version)
        show_version
        ;;
    -c|--compatibility)
        check_compatibility_preinstall
        ;;
    --upgrade)
        main true
        ;;
    "")
        main
        ;;
    *)
        print_error "Unknown option: $1"
        echo "Run './$INSTALLER_NAME --help' for usage information"
        exit 1
        ;;
esac

exit 0
