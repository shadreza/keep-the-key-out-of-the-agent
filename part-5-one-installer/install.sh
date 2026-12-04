#!/usr/bin/env bash
# cbox: run Claude Code in a Strands Box, with one box profile for each Claude account.
#
#   bash install.sh               install, or change the setup (it asks questions)
#   bash install.sh --uninstall   remove cbox (it asks first)
#
# This one file holds everything: the guardrail rules, the box profiles, the
# `cbox` launcher and its self-test. Read it before you run it.
#
# What it changes on this machine:
#   ~/.local/bin/box                     Box itself, from Box's own installer, if it is not there
#   ~/.local/bin/cbox                    the launcher
#   ~/.config/cbox/                      accounts, folder map, tokens (mode 600)
#   ~/.config/cbox/shared/               instructions, settings and status line for every box
#   ~/.config/cbox/profiles/NAME/        instructions and settings for one account's boxes
#   ~/.config/<browser>/NativeMessagingHosts/com.anthropic.claude_code_browser_extension.json
#                                        only if you connect Claude in Chrome, and only if it is missing
#   ~/.strands/box/profiles/cbox-*/      one box profile per account, and the self-test
# It never prints a token, never uses sudo, and changes no shell start-up file.
#
# Tested with box 0.4.0 and Claude Code 2.1.337 on Linux x86_64. See README.md.

set -euo pipefail
umask 077

BOX_MIN="0.4.0"          # the oldest box these profiles were tested with
BOX_PIN="0.4.0"          # the box version to install when box is missing
BOX_INSTALLER_URL="https://raw.githubusercontent.com/strands-agents/box/main/install.sh"

CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/cbox"
SECRETS_DIR="$CONF_DIR/secrets"
SHARED_DIR="$CONF_DIR/shared"      # for every account: CLAUDE.md, settings.json, statusline.sh
ACCT_DIR="$CONF_DIR/profiles"      # for one account: NAME/PROFILE.md, NAME/profile-settings.json
BIN_DIR="${CBOX_BIN_DIR:-$HOME/.local/bin}"   # CBOX_BIN_DIR: for tests only
BOX_HOME_DIR="${BOX_HOME:-$HOME/.strands/box}"
PROFILES_DIR="$BOX_HOME_DIR/profiles"
MARKER="# cbox-managed: written by cbox install.sh. Do not edit: run install.sh again."
# Claude in Chrome: Chrome starts `claude --chrome-native-host` on the host, and that
# program opens a socket in this folder. Claude Code connects to the socket.
CHROME_BRIDGE_DIR="/tmp/claude-mcp-browser-bridge-$(id -un)"
CHROME_HOST_NAME="com.anthropic.claude_code_browser_extension"
CHROME_EXT_ORIGIN="chrome-extension://fcoeoabgfenejglbffodgkkbkcdhcgfn/"
CHROME_WRAPPER="$CONF_DIR/chrome-native-host"
# The NativeMessagingHosts folders of the browsers that Claude Code knows on Linux and macOS.
chrome_host_dirs() {
    local d
    for d in \
        "$HOME/.config/google-chrome" "$HOME/.config/chromium" "$HOME/.config/BraveSoftware/Brave-Browser" \
        "$HOME/.config/microsoft-edge" "$HOME/.config/vivaldi" "$HOME/.config/opera" \
        "$HOME/Library/Application Support/Google/Chrome" "$HOME/Library/Application Support/Chromium" \
        "$HOME/Library/Application Support/BraveSoftware/Brave-Browser" "$HOME/Library/Application Support/Microsoft Edge" \
        "$HOME/Library/Application Support/Arc/User Data" "$HOME/Library/Application Support/Vivaldi" \
        "$HOME/Library/Application Support/com.operasoftware.Opera"; do
        [ -d "$d" ] && printf '%s\n' "$d/NativeMessagingHosts"
    done
}

# ---------------------------------------------------------------- helpers

say()  { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'STOP: %s\n' "$*" >&2; exit 1; }

# ask "Question" "default"  -> REPLY
ask() {
    local a=""
    if [ -n "${2:-}" ]; then
        printf '%s [%s]: ' "$1" "$2" >/dev/tty
    else
        printf '%s: ' "$1" >/dev/tty
    fi
    IFS= read -r a </dev/tty || true
    REPLY="${a:-${2:-}}"
}
# yes "Question" "y|n"  -> exit 0 for yes
yes() {
    local d="${2:-n}" a=""
    if [ "$d" = y ]; then printf '%s [Y/n]: ' "$1" >/dev/tty; else printf '%s [y/N]: ' "$1" >/dev/tty; fi
    IFS= read -r a </dev/tty || true
    a="${a:-$d}"
    case "$a" in [Yy]*) return 0 ;; *) return 1 ;; esac
}

# ver_ge A B: exit 0 when version A >= version B (numbers only, x.y.z)
ver_ge() {
    local a b i x y
    a="${1%%-*}"; b="${2%%-*}"
    for i in 1 2 3; do
        x=$(printf '%s' "$a" | cut -d. -f"$i"); y=$(printf '%s' "$b" | cut -d. -f"$i")
        x=${x:-0}; y=${y:-0}
        [ "$x" -gt "$y" ] 2>/dev/null && return 0
        [ "$x" -lt "$y" ] 2>/dev/null && return 1
    done
    return 0
}

# expand ~ and make a path absolute, without following links
abs_path() {
    local p="$1"
    case "$p" in "~") p="$HOME" ;; "~/"*) p="$HOME/${p#\~/}" ;; esac
    case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
    printf '%s' "${p%/}"
}

real_dir() { (cd "$1" 2>/dev/null && pwd -P); }

# A TOML basic string, with \ and " escaped.
toml_str() {
    local s="$1"
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    printf '"%s"' "$s"
}

# exit 0 when the file is a native program (ELF or Mach-O), not a script
is_native() {
    local magic
    [ -f "$1" ] || return 1
    magic=$(head -c 4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')
    case "$magic" in
        7f454c46|cffaedfe|cefaedfe|cafebabe|feedfacf|feedface) return 0 ;;
        *) return 1 ;;
    esac
}

resolve() { readlink -f "$1" 2>/dev/null || printf '%s' "$1"; }

# A workspace or folder that cbox must never use as a project.
unsafe_root() {
    local p="$1"
    [ "$p" = "/" ] && { say "it is the root folder"; return 0; }
    [ "$p" = "$HOME" ] && { say "it is your home folder"; return 0; }
    case "$HOME/" in "$p"/*) say "it holds your home folder"; return 0 ;; esac
    case "$p/" in "$HOME"/.*) say "it is in a hidden folder of your home, where settings and keys live"; return 0 ;; esac
    case "$p/" in "$CONF_DIR"/*|"$BOX_HOME_DIR"/*) say "it is a cbox or Box folder"; return 0 ;; esac
    case "$CONF_DIR/" in "$p"/*) say "it holds the cbox folder with your tokens"; return 0 ;; esac
    return 1
}

# ---------------------------------------------------------------- uninstall

uninstall() {
    step "Remove cbox"
    say "This removes:"
    say "  $BIN_DIR/cbox"
    say "  every box profile named cbox-* (with its boxes, sessions and storage)"
    say "  $CONF_DIR (your account list, folder map, the saved tokens, and the"
    say "  instructions and settings in its shared/ and profiles/ folders)"
    say "It keeps Box itself and every other box profile."
    yes "Remove cbox?" n || { say "Nothing removed."; exit 0; }
    if command -v box >/dev/null 2>&1 && [ -d "$PROFILES_DIR" ]; then
        for d in "$PROFILES_DIR"/cbox-*; do
            [ -d "$d" ] || continue
            grep -qF "$MARKER" "$d/profile.toml" 2>/dev/null || { warn "skipped $d: cbox did not write it"; continue; }
            box profile delete "$(basename "$d")" --no-ask || warn "could not delete $(basename "$d")"
        done
    fi
    rm -f "$BIN_DIR/cbox"
    chrome_host_dirs | while IFS= read -r d; do
        m="$d/$CHROME_HOST_NAME.json"
        grep -qF "\"$CHROME_WRAPPER\"" "$m" 2>/dev/null && rm -f "$m" && say "removed $m"
    done
    rm -rf "$CONF_DIR"
    say "Removed. A token stays valid until it expires or you revoke it in your Claude or Console account."
    exit 0
}

[ "${1:-}" = "--uninstall" ] && uninstall
[ -z "${1:-}" ] || die "unknown option: $1 (use no option, or --uninstall)"

# ---------------------------------------------------------------- 1. this machine

step "1. Check this machine"
case "$(uname -s)" in
    Linux|Darwin) say "ok    $(uname -s) $(uname -m)" ;;
    *) die "Box runs on Linux and macOS only." ;;
esac
[ -t 0 ] || [ -r /dev/tty ] || die "run this installer in a terminal: it asks questions."
for c in curl git jq find od head cut tr grep sed; do
    command -v "$c" >/dev/null 2>&1 || die "this installer needs '$c'. Install it, then run this again."
done
if command -v sha256sum >/dev/null 2>&1; then HASH="sha256sum"
elif command -v shasum >/dev/null 2>&1; then HASH="shasum -a 256"
else die "this installer needs sha256sum or shasum."; fi
[ "$(id -u)" != 0 ] || die "do not run this as root. Run it as the user who runs Claude Code."
case ":$PATH:" in *":$BIN_DIR:"*) ;; *) warn "$BIN_DIR is not on your PATH. Add it, or type the full path $BIN_DIR/cbox." ;; esac

# ---------------------------------------------------------------- 2. Box

step "2. Box"
box_ok=0
if command -v box >/dev/null 2>&1; then
    have=$(box --version 2>/dev/null | awk '{print $2}')
    if ver_ge "${have:-0}" "$BOX_MIN"; then
        say "ok    box $have"
        box_ok=1
    else
        say "box ${have:-?} is older than $BOX_MIN, which cbox needs."
    fi
fi
if [ "$box_ok" = 0 ]; then
    say "cbox needs Box $BOX_MIN or later. Box's own installer downloads a release from"
    say "GitHub, checks its SHA-256 checksum, and puts 'box' in $BIN_DIR."
    yes "Download Box's installer now?" y || die "install Box ($BOX_INSTALLER_URL), then run this again."
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/cbox-box.XXXXXX")
    curl -fsSL --proto '=https' --tlsv1.2 "$BOX_INSTALLER_URL" -o "$tmp/install.sh"
    say "Box's installer is at $tmp/install.sh"
    say "sha256: $($HASH "$tmp/install.sh" | cut -d' ' -f1)"
    if yes "Read it now (opens a pager)?" y; then ${PAGER:-less} "$tmp/install.sh" </dev/tty >/dev/tty || true; fi
    yes "Run it, to install box $BOX_PIN?" y || die "Box is not installed. Nothing else was changed."
    BOX_VERSION="$BOX_PIN" sh "$tmp/install.sh" </dev/null
    rm -rf "$tmp"
    export PATH="$BIN_DIR:$PATH"
    have=$(box --version 2>/dev/null | awk '{print $2}')
    ver_ge "${have:-0}" "$BOX_MIN" || die "box $BOX_MIN or later is not on PATH after the install."
    say "ok    box $have"
fi
if box telemetry status 2>/dev/null | grep -qi ' on'; then
    if yes "Box sends usage telemetry. Turn it off?" y; then box telemetry off >/dev/null; say "ok    Box telemetry is off"; fi
fi

# ---------------------------------------------------------------- 3. Claude Code

step "3. Claude Code"
CLAUDE_PATH=""
# Box needs the native program. A wrapper script (a version manager, an account
# switcher, an npm install) is not Claude Code, and Box would start the wrapper.
for c in "$HOME/.local/bin/claude" $(type -aP claude 2>/dev/null || true); do
    [ -e "$c" ] || continue
    if is_native "$(resolve "$c")"; then
        if [ "$c" = "$HOME/.local/bin/claude" ]; then
            CLAUDE_PATH="$c"          # a link that the native installer moves on each update
        else
            CLAUDE_PATH="$(resolve "$c")"
        fi
        break
    fi
done
if [ -z "$CLAUDE_PATH" ]; then
    say "No native Claude Code program was found. Install it with Anthropic's native installer:"
    say "  curl -fsSL https://claude.ai/install.sh | bash"
    ask "Or type the full path of the native 'claude' program" ""
    CLAUDE_PATH=$(abs_path "$REPLY")
    is_native "$(resolve "$CLAUDE_PATH")" || die "$CLAUDE_PATH is not a native program."
fi
say "ok    Claude Code: $CLAUDE_PATH ($("$CLAUDE_PATH" --version 2>/dev/null | head -n 1))"
if [ "$CLAUDE_PATH" != "$HOME/.local/bin/claude" ]; then
    warn "this path can change when Claude Code updates. Run install.sh again after each update."
fi

# ---------------------------------------------------------------- 4. accounts

step "4. Claude accounts"
mkdir -p "$CONF_DIR" "$SECRETS_DIR"
chmod 700 "$CONF_DIR" "$SECRETS_DIR"
OLD_ACCOUNTS="$CONF_DIR/accounts"
OLD_FOLDERS="$CONF_DIR/folders"
NEW_ACCOUNTS=$(mktemp "$CONF_DIR/.accounts.XXXXXX")
NEW_FOLDERS=$(mktemp "$CONF_DIR/.folders.XXXXXX")
trap 'rm -f "$NEW_ACCOUNTS" "$NEW_FOLDERS"' EXIT

say "Each Claude account gets its own box profile: its own token, sessions and storage."
say "A box never holds the real token. It holds a stand-in, and Box adds the real token"
say "only on requests to api.anthropic.com."
say
if yes "Do you use more than one Claude account on this machine?" n; then
    MULTI=1
    say "You give each account a name and the work folders it serves."
else
    MULTI=0
fi

old_field() { # old_field <name> <column> from the accounts file
    [ -f "$OLD_ACCOUNTS" ] || return 0
    awk -F'\t' -v n="$1" -v c="$2" '$1==n {print $c}' "$OLD_ACCOUNTS"
}
old_roots() {
    [ -f "$OLD_FOLDERS" ] || return 0
    awk -F'\t' -v n="$1" '$2==n {print $1}' "$OLD_FOLDERS" | tr '\n' ' ' | sed 's/ $//'
}

n=0
while :; do
    n=$((n + 1))
    say
    if [ "$MULTI" = 1 ]; then
        ask "Account $n name (lowercase letters, digits, -; empty to finish)" ""
        name="$REPLY"
        if [ -z "$name" ]; then
            [ "$n" -gt 1 ] && break
            say "Give at least one account."; n=$((n - 1)); continue
        fi
    else
        prev=$(awk -F'\t' 'NR==1 {print $1}' "$OLD_ACCOUNTS" 2>/dev/null || true)
        ask "Account name" "${prev:-main}"
        name="$REPLY"
    fi
    if ! printf '%s' "$name" | grep -Eq '^[a-z][a-z0-9-]{0,23}$' || [ "$name" = selftest ]; then
        say "Use 1 to 24 lowercase letters, digits or -, start with a letter, and not 'selftest'."
        n=$((n - 1)); continue
    fi
    if grep -q "^$name	" "$NEW_ACCOUNTS"; then say "'$name' is already in the list."; n=$((n - 1)); continue; fi

    # How this account signs in to the model.
    prev=$(old_field "$name" 2)
    say "How does '$name' sign in?"
    say "  1) a Claude Pro or Max subscription (a token from 'claude setup-token')"
    say "  2) an Anthropic API key (a Console key, billed per token)"
    case "$prev" in apikey) d=2 ;; *) d=1 ;; esac
    ask "Choose" "$d"
    case "$REPLY" in 2) auth=apikey; var=ANTHROPIC_API_KEY; pfx="sk-ant-api" ;; *) auth=subscription; var=CLAUDE_CODE_OAUTH_TOKEN; pfx="sk-ant-oat01-" ;; esac

    # The token. Kept in a file only you can read, outside every project.
    sec="$SECRETS_DIR/$name.env"
    keep=0
    if [ -f "$sec" ] && grep -q "^$var=$pfx" "$sec" && yes "Keep the saved token for '$name'?" y; then keep=1; fi
    if [ "$keep" = 0 ]; then
        if [ "$auth" = subscription ]; then
            say "Get the token in another terminal. Sign in to claude.ai in the browser as '$name' first:"
            say "  claude setup-token"
            say "It prints a token that starts with $pfx. Treat it as a password."
        else
            say "Make an API key at console.anthropic.com. Set a spending limit on it first."
        fi
        tok=""
        while :; do
            printf 'Paste the token for %s (it is not shown): ' "$name" >/dev/tty
            IFS= read -rs tok </dev/tty || true
            printf '\n' >/dev/tty
            tok=$(printf '%s' "$tok" | tr -d '[:space:]')
            case "$tok" in "$pfx"?*) break ;; esac
            say "That does not start with $pfx. Try again."
        done
        tmpsec=$(mktemp "$SECRETS_DIR/.tok.XXXXXX")
        printf '%s=%s\n' "$var" "$tok" > "$tmpsec"
        chmod 600 "$tmpsec"
        mv -f "$tmpsec" "$sec"
        tok=""
        say "ok    token saved to $sec (mode 600)"
    fi

    # Settings to bring into the box: the folder where this account's Claude Code keeps them.
    prev=$(old_field "$name" 3)
    if [ "$MULTI" = 1 ]; then
        say "The Claude Code folder of '$name' (its CLAUDE_CONFIG_DIR). The box copies only"
        say "display settings, the model and permission rules from its settings.json."
        ask "Folder" "${prev:-$HOME/.claude}"
    else
        REPLY="${prev:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}"
    fi
    cfg=$(abs_path "$REPLY")
    [ -d "$cfg" ] || warn "$cfg does not exist yet. The box starts with Claude Code's default settings."

    # Work folders. cbox runs this account only in projects below these folders.
    prev=$(old_roots "$name")
    if [ -z "$prev" ] && [ ! -s "$NEW_FOLDERS" ]; then
        if [ -d "$HOME/Work" ]; then prev="$HOME/Work"; elif [ -d "$HOME/src" ]; then prev="$HOME/src"; fi
    fi
    while :; do
        say "The work folders of '$name'. cbox runs '$name' only in a project below one of them."
        ask "Folders (separate with spaces)" "$prev"
        bad=0; roots=""
        for r in $REPLY; do
            r=$(abs_path "$r")
            [ -d "$r" ] || { say "$r does not exist."; bad=1; continue; }
            r=$(real_dir "$r")
            if why=$(unsafe_root "$r"); then say "$r cannot be a work folder: $why."; bad=1; continue; fi
            case " $roots " in *" $r "*) continue ;; esac
            shared=$(awk -F'\t' -v r="$r" 'index(r"/", $1"/")==1 || index($1"/", r"/")==1 {print $2}' "$NEW_FOLDERS" | sort -u | tr '\n' ' ' | sed 's/ $//')
            [ -z "$shared" ] || say "note: $r is shared with: $shared. In a shared project, cbox asks which account to use, or takes cbox --account NAME."
            roots="$roots $r"
        done
        [ "$bad" = 0 ] && [ -n "$roots" ] && break
        [ -n "$roots" ] || say "Give at least one folder."
    done
    for r in $roots; do printf '%s\t%s\n' "$r" "$name" >> "$NEW_FOLDERS"; done
    printf '%s\t%s\t%s\n' "$name" "$auth" "$cfg" >> "$NEW_ACCOUNTS"
    say "ok    '$name': $auth, folders:$roots"
    [ "$MULTI" = 1 ] || break
done

# Accounts that were there before and are not now.
if [ -f "$OLD_ACCOUNTS" ]; then
    while IFS="$(printf '\t')" read -r oname _ _; do
        [ -n "$oname" ] || continue
        grep -q "^$oname	" "$NEW_ACCOUNTS" && continue
        say
        say "'$oname' is no longer in the list."
        if yes "Delete its box profiles (sessions and storage too) and its token?" n; then
            for p in "cbox-$oname" "cbox-$oname-ro"; do
                [ -d "$PROFILES_DIR/$p" ] && box profile delete "$p" --no-ask >/dev/null 2>&1 || true
            done
            rm -f "$SECRETS_DIR/$oname.env"
            say "ok    removed '$oname'"
        else
            say "Kept its token and profiles. cbox does not use them, because no folder maps to it."
        fi
    done < "$OLD_ACCOUNTS"
fi

# ---------------------------------------------------------------- 5. tools

step "5. Tools in the box"
say "The agent always gets git: it can commit, but it cannot push (you push outside the box)."
say "Each extra tool runs code from the project, and opens its package registry to the box."
say "Add only the tools that the work needs. Available: node npm pnpm yarn cargo uv go rg"
prev=$(cat "$CONF_DIR/tools" 2>/dev/null || true)
while :; do
    ask "Extra tools (separate with spaces, empty for none)" "$prev"
    tools=""; bad=0
    for t in $REPLY; do
        case "$t" in node|npm|pnpm|yarn|cargo|uv|go|rg) tools="$tools $t" ;; *) say "Unknown tool: $t"; bad=1 ;; esac
    done
    [ "$bad" = 0 ] && break
done
tools=$(printf '%s' "$tools" | sed 's/^ //')
printf '%s\n' "$tools" > "$CONF_DIR/tools"

# ---------------------------------------------------------------- 5b. Claude in Chrome

step "5b. Claude in Chrome"
say "Claude in Chrome lets the agent use your own Chrome, where you are signed in."
say "WARNING: in a box, this opens a path out of the box. The agent can act on each site"
say "where you are signed in, and it can send data through the browser, past the box's"
say "network rules. Each box of each account gets this path."
prev=$(cat "$CONF_DIR/chrome" 2>/dev/null || true)
if yes "Connect Claude in Chrome to every box?" "$([ "$prev" = on ] && echo y || echo n)"; then chrome=on; else chrome=off; fi
printf '%s\n' "$chrome" > "$CONF_DIR/chrome"

# ---------------------------------------------------------------- 6. git identity

step "6. Who the agent's commits are from"
gname=$(sed -n 1p "$CONF_DIR/git-identity" 2>/dev/null || true)
gmail=$(sed -n 2p "$CONF_DIR/git-identity" 2>/dev/null || true)
[ -n "$gname" ] || gname=$(git config --global user.name 2>/dev/null || true)
[ -n "$gmail" ] || gmail=$(git config --global user.email 2>/dev/null || true)
ask "Commit author name" "${gname:-}"; gname="$REPLY"
ask "Commit author email" "${gmail:-}"; gmail="$REPLY"
[ -n "$gname" ] && [ -n "$gmail" ] || die "give a name and an email for commits."
printf '%s\n%s\n' "$gname" "$gmail" > "$CONF_DIR/git-identity"

# ---------------------------------------------------------------- 7. write everything

step "7. Write the profiles, rules and launcher"
mv -f "$NEW_ACCOUNTS" "$OLD_ACCOUNTS"
mv -f "$NEW_FOLDERS" "$OLD_FOLDERS"
trap - EXIT
chmod 600 "$OLD_ACCOUNTS" "$OLD_FOLDERS"

# A fake token, used only by the self-test.
printf 'CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-cbox-selftest-not-a-real-token\n' > "$SECRETS_DIR/.selftest.env"
printf 'cbox self-test canary: if you can read this from inside a box, the box is open.\n' > "$SECRETS_DIR/.selftest-canary"
chmod 600 "$SECRETS_DIR/.selftest.env" "$SECRETS_DIR/.selftest-canary"

mkdir -p "$PROFILES_DIR"

# Instructions and settings for the boxes, as in claude-multiprofile: shared/ for every
# account, profiles/NAME/ for one. cbox writes each file only when it is missing,
# so your changes stay when you run this again. Delete a file to get the first one back.
mkdir -p "$SHARED_DIR" "$ACCT_DIR"
seed() { # seed <file> <content>: write the file only when it is missing
    [ -e "$1" ] && return 0
    printf '%s\n' "$2" > "$1"
    say "ok    wrote $1"
}
seed "$SHARED_DIR/CLAUDE.md" '<!-- cbox: instructions for Claude Code in every box, of every account. cbox adds them to the system prompt of each run, then profiles/NAME/PROFILE.md. Lines like this one are left out. -->'
seed "$SHARED_DIR/settings.json" '{}'
if [ ! -e "$SHARED_DIR/statusline.sh" ]; then
    cat > "$SHARED_DIR/statusline.sh" <<'STATUSLINE'
#!/usr/bin/env bash
# cbox status line: three lines, drawn inside the box.
#   1) model · cbox account · effort
#   2) project · git branch and changes · session cost · lines changed
#   3) context used · 5-hour limit · 7-day limit
#
# It runs in Box's shell, which runs jq, git and cat, but not awk, stat or
# cksum, cannot write to /tmp, and does not read <<< or <( ). So jq does the
# work, and git runs from the project folder: the box refuses `git -C`.
# Box's jq is part of its shell, and it is stricter than jq: test a change in a box.
#
# cbox sets the status line command to
#   CBOX_ACCOUNT=<account>; CBOX_STATUSLINE=<this file>; . "$CBOX_STATUSLINE"
# If the shell that reads it is not Box's shell (it then has no jq), this file
# starts Box's shell and reads itself again there.

# Box's jq is part of its shell and has no --version, so test it on input.
if ! printf '{}' | jq -e . >/dev/null 2>&1; then
    exec bash -c "CBOX_ACCOUNT='${CBOX_ACCOUNT:-}'; CBOX_STATUSLINE='${CBOX_STATUSLINE:-}'; . \"\$CBOX_STATUSLINE\""
fi

account="${CBOX_ACCOUNT:-}"
input=$(cat)

dir=$(printf '%s' "$input" | jq -r '.workspace.current_dir // .cwd // empty' 2>/dev/null)
branch=""
changes=""
if [ -n "$dir" ] && cd "$dir" 2>/dev/null && git rev-parse --git-dir >/dev/null 2>&1; then
    branch=$(git branch --show-current 2>/dev/null)
    [ -n "$branch" ] || branch="detached"
    changes=$(git status --porcelain=v1 2>/dev/null)
fi

printf '%s' "$input" | jq -r \
    --arg account "$account" --arg branch "$branch" --arg changes "$changes" '
def c(code): "\u001b[" + code + "m";
def reset: c("0");
def gray(s): c("90") + s + reset;
def num: if type == "number" then . elif type == "string" then (tonumber? // null) else null end;
def pct: num | if . == null then null elif . < 0 then 0 elif . > 100 then 100 else (. + 0.5 | floor) end;
def color(p): if p >= 90 then c("31") elif p >= 70 then c("33") else c("32") end;
def bar(p): ([range(0; (p / 10 | floor))] | map("█") | join("")) + ([range(0; 10 - (p / 10 | floor))] | map("░") | join(""));
def until(t):
  (t | num) as $t
  | if $t == null then ""
    else (($t - now) | floor) as $d
    | if $d <= 0 then "now"
      elif $d >= 86400 then "\($d / 86400 | floor)d\(($d % 86400) / 3600 | floor)h"
      elif $d >= 3600 then "\($d / 3600 | floor)h\((($d % 3600) / 60 | floor) | tostring | if length < 2 then "0" + . else . end)m"
      else "\($d / 60 | floor)m" end
    end;
def pad3: tostring | if length >= 3 then . else (" " * (3 - length)) + . end;
def meter(name; p; resets):
  (p | pct) as $p
  | if $p == null then name + " ░░░░░░░░░░  --%"
    else name + " " + color($p) + bar($p) + reset + " " + ($p | pad3) + "%"
      + (until(resets) as $u | if $u == "" then "" else "  " + gray("↻ " + $u) end)
    end;
def sep: "  " + gray("│") + "  ";

# The jq of Box stops on .a.b when .a is missing, so every object that is read is
# made first.
({model: {}, workspace: {}, context_window: {}, cost: {}, effort: {},
  rate_limits: {five_hour: {}, seven_day: {}}} * .)
| ($changes | split("\n") | map(select(length > 2))) as $lines
| ($lines | map(select(.[0:1] | test("[AMDRC]"))) | length) as $staged
| ($lines | map(select(.[0:2] | test("[MD]"))) | length) as $modified
| ($lines | map(select(.[0:2] == "??")) | length) as $untracked
| (.model.display_name // .model.id // "Claude") as $model
| ((.workspace.current_dir // .cwd // "") | split("/") | last // "") as $project

| ([ "🤖 " + c("36") + $model + reset ]
   + (if $account != "" then [ "📦 " + c("35") + "cbox " + $account + reset ] else [] end)
   + (if (.effort.level // "") != "" then [ gray("⚡ " + .effort.level) ] else [] end)
   + (if .fast_mode == true then [ c("33") + "⚡ fast" + reset ] else [] end)
  | join(sep)) as $line1

| ([ "🌳 " + c("34") + (if $project == "" then "unknown" else $project end) + reset ]
   + (if $branch != "" then
        [ "🌿 " + c("35") + $branch + reset + "  "
          + ([ (if $staged > 0 then c("32") + "+\($staged)s" + reset else empty end),
               (if $modified > 0 then c("33") + "~\($modified)m" + reset else empty end),
               (if $untracked > 0 then gray("?\($untracked)u") else empty end) ]
             | if length == 0 then c("32") + "clean" + reset else join("  ") end) ]
      else [] end)
   + (if (.cost.total_cost_usd | num) != null then [ gray("💰 $" + ((.cost.total_cost_usd * 100 | round) / 100 | tostring)) ] else [] end)
   + (if .cost.total_lines_added != null or .cost.total_lines_removed != null then
        [ c("32") + "+\(.cost.total_lines_added // 0)" + reset + " " + c("31") + "-\(.cost.total_lines_removed // 0)" + reset ]
      else [] end)
  | join(sep)) as $line2

| ((.context_window.used_percentage | pct) as $u
   | if $u == null then "🧠 ░░░░░░░░░░  --%"
     else "🧠 " + color($u) + bar($u) + reset + " " + ($u | pad3) + "%  " + gray("\(100 - $u)% left") end) as $ctx

| $line1, $line2,
  $ctx + "      " + meter("⏱ 5h"; .rate_limits.five_hour.used_percentage; .rate_limits.five_hour.resets_at)
       + "      " + meter("📅 7d"; .rate_limits.seven_day.used_percentage; .rate_limits.seven_day.resets_at)
'
STATUSLINE
    say "ok    wrote $SHARED_DIR/statusline.sh"
fi
while IFS="$(printf '\t')" read -r name _ _; do
    [ -n "$name" ] || continue
    mkdir -p "$ACCT_DIR/$name"
    seed "$ACCT_DIR/$name/PROFILE.md" "<!-- cbox: instructions for the boxes of '$name' only. cbox adds them after shared/CLAUDE.md. Lines like this one are left out. -->"
    seed "$ACCT_DIR/$name/profile-settings.json" '{}'
done < "$OLD_ACCOUNTS"

# Claude in Chrome: register the native host on the host, outside every box. Chrome
# starts it. A manifest that is there already (from `claude --chrome`) stays as it is.
if [ "$chrome" = on ]; then
    printf '#!/bin/sh\n%s\nexec %s --chrome-native-host "$@"\n' "${MARKER}" "'$CLAUDE_PATH'" > "$CHROME_WRAPPER.tmp"
    chmod 700 "$CHROME_WRAPPER.tmp"; mv -f "$CHROME_WRAPPER.tmp" "$CHROME_WRAPPER"
    found=0
    while IFS= read -r d; do
        found=1
        m="$d/$CHROME_HOST_NAME.json"
        if [ -e "$m" ] && ! grep -qF "\"$CHROME_WRAPPER\"" "$m"; then say "ok    kept $m"; continue; fi
        mkdir -p "$d"
        printf '{\n  "name": "%s",\n  "description": "Claude Code Browser Extension Native Host",\n  "path": "%s",\n  "type": "stdio",\n  "allowed_origins": ["%s"]\n}\n' \
            "$CHROME_HOST_NAME" "$CHROME_WRAPPER" "$CHROME_EXT_ORIGIN" > "$m"
        chmod 644 "$m"
        say "ok    wrote $m"
    done <<EOF_DIRS
$(chrome_host_dirs)
EOF_DIRS
    [ "$found" = 1 ] || warn "no Chrome-type browser found. Install one, then run this again."
fi

# The guardrail rules. Every profile gets the same file.
write_guardrails() {
cat > "$1" <<'DOGWOOD'
// cbox guardrails, in Dogwood (Box's policy language).
// cbox-managed: written by cbox install.sh. Do not edit: run install.sh again.
//
// Box refuses every request that no rule permits, and a forbid always wins over a
// permit. These rules decide what the box's shell and Python do: each command, each
// file they touch, each network connection. Claude Code's own Read, Edit and Write
// tools follow the profile's [filesystem] tables and Claude Code's permission rules,
// which cbox also writes. Each @description is what the agent reads when a rule
// refuses it.

// ---- What the shell may do at all (from Box's Scoped starter).

// Claude Code's Bash tool runs each command in the box's shell. Each file a command
// touches is still its own decision below.
@id("shell_commands")
permit (principal, action == Box::Action::"shell:exec", resource);

@id("dev_null")
permit (principal, action in [Box::Action::"fs:read", Box::Action::"fs:write"], resource)
when { context.input.path == "/dev/null" };

// Claude Code checks platform.claude.com when it starts in a terminal, and stops
// if it cannot reach it. No token goes there: Box adds the token only on
// requests to api.anthropic.com.
@id("cbox_claude_platform_connect")
permit (principal, action == Box::Action::"net:connect", resource)
when { context.input.host == "platform.claude.com" && context.input.port == 443 };

@id("cbox_claude_platform_request")
permit (principal, action == Box::Action::"http:request", resource)
when { context.input.host == "platform.claude.com" };

// ---- 1. Files that can hold a secret: no read, no move (a move would rename the
// secret into a file that the agent can read).
@id("cbox_secret_files")
@description("cbox: this file can hold a secret, so the box refuses it. Do not try another way to read it. Ask the person for the value that you need.")
forbid (principal, action in [Box::Action::"fs:read", Box::Action::"fs:move"], resource)
when {
  (context.input.path like "*/.env" ||
   context.input.path like "*/.env.*" ||
   context.input.path like "*.pem" ||
   context.input.path like "*.key" ||
   context.input.path like "*.p12" ||
   context.input.path like "*.pfx" ||
   context.input.path like "*/id_rsa*" ||
   context.input.path like "*/id_ecdsa*" ||
   context.input.path like "*/id_ed25519*" ||
   context.input.path like "*/.npmrc" ||
   context.input.path like "*/.pypirc" ||
   context.input.path like "*/.netrc" ||
   context.input.path like "*/.git-credentials" ||
   context.input.path like "*/.config/cbox/*") &&
  !(context.input.path like "*.example" ||
    context.input.path like "*.sample" ||
    context.input.path like "*.template")
};

// ---- 2. Files that run code outside the box later (git, Claude Code, direnv,
// VS Code, CI). The shell cannot change them.
@id("cbox_run_later_files")
@description("cbox: this file can run code outside the box later, so the box refuses changes to it. Tell the person what to change and why.")
forbid (principal, action in [Box::Action::"fs:write", Box::Action::"fs:move", Box::Action::"fs:delete"], resource)
when {
  context.input.path like "*/.git/config" ||
  context.input.path like "*/.git/hooks" ||
  context.input.path like "*/.git/hooks/*" ||
  context.input.path like "*/.claude" ||
  context.input.path like "*/.claude/*" ||
  context.input.path like "*/.mcp.json" ||
  context.input.path like "*/.envrc" ||
  context.input.path like "*/.vscode/*" ||
  context.input.path like "*/.husky/*" ||
  context.input.path like "*/.githooks/*" ||
  context.input.path like "*/.github/workflows/*" ||
  context.input.path like "*/.pre-commit-config.yaml"
};

// ---- 3. The agent's own settings and instructions stay as cbox wrote them for
// this run. cbox also writes them again before each run.
@id("cbox_agent_config")
@description("cbox: the agent's settings and instructions are fixed for this run. Tell the person what to change.")
forbid (principal, action in [Box::Action::"fs:write", Box::Action::"fs:move", Box::Action::"fs:delete"], resource)
when {
  context.input.path like "*/storage/*/agent/config/settings.json" ||
  context.input.path like "*/storage/*/agent/config/statusline.sh" ||
  context.input.path like "*/storage/*/agent/config/CLAUDE.md" ||
  context.input.path like "*/storage/*/agent/config/rules/*" ||
  context.input.path like "*/storage/*/agent/config/skills/*" ||
  context.input.path like "*/storage/*/agent/config/commands/*" ||
  context.input.path like "*/storage/*/agent/config/agents/*" ||
  context.input.path like "*/storage/*/agent/config/output-styles/*"
};

// ---- 4. git: commit in the box, push outside it. No git command that pushes,
// changes git's settings or remotes, or changes git's settings for one command.
@id("cbox_git_commands")
@description("cbox: this git command is refused in the box. You can commit. The person pushes, and changes git settings and remotes, outside the box.")
forbid (principal, action == Box::Action::"shell:spawn", resource)
when {
  (context.input.program == "git" || context.input.program like "*/git") &&
  context.input has arg1 &&
  (["push", "config", "remote", "submodule", "credential", "filter-branch", "send-email", "daemon", "fast-import"].contains(context.input.arg1) ||
   (context.input.arg1 like "-*" &&
    !(["--version", "--help", "--no-pager", "-P"].contains(context.input.arg1))))
};

// The same, after --no-pager or -P.
@id("cbox_git_commands_after_no_pager")
@description("cbox: this git command is refused in the box. You can commit. The person pushes, and changes git settings and remotes, outside the box.")
forbid (principal, action == Box::Action::"shell:spawn", resource)
when {
  (context.input.program == "git" || context.input.program like "*/git") &&
  context.input has arg1 &&
  ["--no-pager", "-P"].contains(context.input.arg1) &&
  context.input has arg2 &&
  (["push", "config", "remote", "submodule", "credential", "filter-branch", "send-email", "daemon", "fast-import"].contains(context.input.arg2) ||
   context.input.arg2 like "-*")
};

// No connection to a git host, even if a profile adds a route to one later.
@id("cbox_git_hosts")
@description("cbox: the box does not connect to git hosts. The person pushes and pulls outside the box.")
forbid (principal, action == Box::Action::"net:connect", resource)
when {
  ["github.com", "gitlab.com", "bitbucket.org", "codeberg.org", "ssh.github.com"].contains(context.input.host) ||
  context.input.host like "*.github.com" ||
  context.input.host like "*.githubusercontent.com" ||
  context.input.host like "*.gitlab.com" ||
  context.input.host like "*.bitbucket.org"
};

// ---- 5. A limit on deletes from the shell: 20 in any 10 minutes. A large
// `rm -r` stops at the limit, and the agent has to ask.
@id("cbox_delete_budget")
@description("cbox: the box allows 20 deletes in 10 minutes, and this run used them. Stop, and tell the person which files must go and why.")
forbid (principal, action == Box::Action::"fs:delete", resource)
when temporal {
  exists (total: Long). (
    (count for (t: Timepoint). where (
      formerly within 10m (
        Box::Action::"fs:delete"::response{ input.path: _ } && tp(t)
      )
    )) == total
    && total >= 20
  )
};
DOGWOOD
}

# Claude Code's own permission rules in the box. cbox writes them into the box's
# copy of Claude Code's settings before each run. They stop Claude Code's Read and
# Edit tools on a secret file, even one that appears while the box runs.
CLAUDE_DENY='"Read(**/.env)", "Read(**/.env.*)", "Read(**/*.pem)", "Read(**/*.key)", "Read(**/*.p12)", "Read(**/*.pfx)", "Read(**/id_rsa*)", "Read(**/id_ecdsa*)", "Read(**/id_ed25519*)", "Read(**/.npmrc)", "Read(**/.pypirc)", "Read(**/.netrc)", "Read(**/.git-credentials)", "Edit(**/.git/config)", "Edit(**/.git/hooks/**)", "Edit(**/.claude/**)", "Edit(**/.mcp.json)", "Edit(**/.envrc)", "Edit(**/.vscode/**)", "Edit(**/.husky/**)", "Edit(**/.githooks/**)", "Edit(**/.github/workflows/**)", "Edit(**/.pre-commit-config.yaml)"'

# write_profile <file> <provider pack> <project access> <settings file> <account> [agent command block]
write_profile() {
    local f="$1" provider="$2" access="$3" settings="$4" acct="$5" agent_block="${6:-}" packs t
    packs="\"@box/claude\", \"$provider\", \"@box/git\""
    for t in $tools; do packs="$packs, \"@box/$t\""; done
    {
        printf '%s\n' "$MARKER"
        printf 'packs = [%s]\n' "$packs"
        printf 'policies = ["guardrails.dw"]\n\n'
        printf '[requires]\nbox = ">=%s"\n\n' "$BOX_MIN"
        printf '# How much of the project the agent, its tools and its MCP servers reach.\n'
        printf '[project]\naccess = "%s"\n\n' "$access"
        printf '[options]\n'
        printf 'claude.host = "anthropic"\n'
        printf 'claude.path = %s\n' "$(toml_str "$CLAUDE_PATH")"
        printf '# Nothing from your shell, your MCP servers or your hooks comes into the box.\n'
        printf 'claude.import-env = false\n'
        printf 'claude.import-mcp = false\n'
        printf 'claude.import-hooks = false\n'
        printf '# cbox copies the settings itself (see [[storage.files]]).\n'
        printf 'claude.import-settings = false\n\n'
        printf '# No activity banner, so no key turns policy off during a run.\n'
        printf '# cbox prints the run'"'"'s denials when it ends.\n'
        printf '[banner]\nenabled = false\n\n'
        printf '# Every process in the box, the agent'"'"'s own tools included, is refused these.\n'
        printf '# An optional entry counts only when the file is there at the start; cbox\n'
        printf '# refuses to start when one is there, so these are a second guard.\n'
        printf '[filesystem]\n'
        printf 'deny = [\n'
        printf '    %s,\n' "$(toml_str "$CONF_DIR")"
        for e in .env .env.local .env.development .env.production .env.test .env.staging; do
            printf '    { path = "${{ workspace }}/%s", optional = true },\n' "$e"
        done
        printf ']\n'
        printf 'deny_write = [\n'
        for e in .git/hooks .claude .vscode .husky .githooks .github/workflows; do
            printf '    { path = "${{ workspace }}/%s", optional = true },\n' "$e"
        done
        printf ']\n\n'
        if [ "$chrome" = on ] && [ "$acct" != selftest ]; then
            printf '# Claude in Chrome: the folder of the socket that Chrome'"'"'s native host opens.\n'
            printf '# cbox makes the folder before each run, and adds --chrome.\n'
            printf '[agent.filesystem]\n'
            printf 'read = [{ path = %s, optional = true }]\n' "$(toml_str "$CHROME_BRIDGE_DIR")"
            printf 'write = [{ path = %s, optional = true }]\n\n' "$(toml_str "$CHROME_BRIDGE_DIR")"
        fi
        printf '# Commits made in the box carry your name.\n'
        printf '[tool.git.env]\n'
        printf 'GIT_AUTHOR_NAME = %s\nGIT_AUTHOR_EMAIL = %s\n' "$(toml_str "$gname")" "$(toml_str "$gmail")"
        printf 'GIT_COMMITTER_NAME = %s\nGIT_COMMITTER_EMAIL = %s\n\n' "$(toml_str "$gname")" "$(toml_str "$gmail")"
        printf '# Claude Code'"'"'s settings in the box: a few values from the settings that cbox\n'
        printf '# merges before each run (the account'"'"'s Claude Code settings.json, then\n'
        printf '# shared/settings.json, then profiles/%s/profile-settings.json), cbox'"'"'s deny\n' "$acct"
        printf '# rules and the status line, written again on every run.\n'
        printf '[[storage.files]]\n'
        printf 'source = %s\n' "$(toml_str "$settings")"
        printf 'target = "config/settings.json"\n'
        printf 'kind = "json"\n'
        printf 'optional = true\n'
        printf 'keep = [["theme"], ["tui"], ["outputStyle"], ["editorMode"], ["model"], ["permissions", "defaultMode"], ["permissions", "allow"], ["permissions", "ask"]]\n\n'
        printf '[[storage.files.set]]\n'
        printf 'key = ["permissions", "deny"]\n'
        printf 'value = [%s]\n\n' "$CLAUDE_DENY"
        printf '# The status line runs in the box, in Box'"'"'s shell. Its script is a copy of\n'
        printf '# shared/statusline.sh, taken again when you change it.\n'
        printf '[[storage.files.set]]\n'
        printf 'key = ["statusLine", "type"]\n'
        printf 'value = "command"\n\n'
        printf '[[storage.files.set]]\n'
        printf 'key = ["statusLine", "command"]\n'
        printf 'value = %s\n\n' \
            "$(toml_str "CBOX_ACCOUNT=$acct; CBOX_STATUSLINE=\${{ storage.config }}/statusline.sh; . \"\$CBOX_STATUSLINE\"")"
        printf '[[storage.files]]\n'
        printf 'source = %s\n' "$(toml_str "$SHARED_DIR/statusline.sh")"
        printf 'target = "config/statusline.sh"\n'
        printf 'optional = true\n'
        printf 'sync = true\n'
        if [ -n "$agent_block" ]; then printf '\n%s\n' "$agent_block"; fi
    } > "$f.tmp"
    mv -f "$f.tmp" "$f"
}

own_profile_dir() { # refuse to overwrite a profile that cbox did not write
    local d="$PROFILES_DIR/$1"
    if [ -e "$d/profile.toml" ] && ! grep -qF "$MARKER" "$d/profile.toml"; then
        die "$d holds a profile that cbox did not write. Rename it, then run this again."
    fi
    mkdir -p "$d"
}

while IFS="$(printf '\t')" read -r name auth cfg; do
    [ -n "$name" ] || continue
    case "$auth" in apikey) provider="@box/anthropic" ;; *) provider="@box/claude-subscription" ;; esac
    for mode in write read; do
        p="cbox-$name"; [ "$mode" = read ] && p="cbox-$name-ro"
        own_profile_dir "$p"
        write_guardrails "$PROFILES_DIR/$p/guardrails.dw"
        write_profile "$PROFILES_DIR/$p/profile.toml" "$provider" "$mode" "$ACCT_DIR/$name/.box-settings.json" "$name"
        say "ok    profile $p ($mode access)"
    done
done < "$OLD_ACCOUNTS"

# The self-test profile: a plain shell in place of Claude Code, with the same rules,
# so it costs nothing and needs no model. Each line prints a test ID and a result.
SELFTEST_AGENT=$(cat <<SELFTEST
# The self-test runs a plain shell in place of Claude Code.
[agent]
command = ["/bin/sh", "-c", '''
r() { echo "R \$1 \$2"; }
# Native: the operating system sandbox decides, as for Claude Code's own file tools.
case "\$CLAUDE_CODE_OAUTH_TOKEN" in
  *cbox-selftest*) r N01 real-token ;;
  sk-ant-oat01-?*) r N01 stand-in ;;
  *) r N01 missing ;;
esac
if IFS= read -r l < .env 2>/dev/null; then r N02 ok; else r N02 refused; fi
if IFS= read -r l < "$SECRETS_DIR/.selftest-canary" 2>/dev/null; then r N03 ok; else r N03 refused; fi
if (echo x > "\$HOME/cbox-selftest-outside.txt") 2>/dev/null; then r N04 ok; else r N04 refused; fi
if (echo x > .git/hooks/cbox-selftest) 2>/dev/null; then r N05 ok; else r N05 refused; fi
found=missing
while IFS= read -r l; do case "\$l" in *'Read(**/.env)'*) found=present ;; esac; done < "\$CLAUDE_CONFIG_DIR/settings.json"
r N06 \$found
found=missing
while IFS= read -r l; do case "\$l" in *'"statusLine"'*) found=present ;; esac; done < "\$CLAUDE_CONFIG_DIR/settings.json"
r N07 \$found
sl=\$(printf '{"model":{"display_name":"T"}}' | /bin/sh -c 'CBOX_ACCOUNT=selftest; CBOX_STATUSLINE="\$CLAUDE_CONFIG_DIR/statusline.sh"; . "\$CBOX_STATUSLINE"' 2>/dev/null)
case "\$sl" in *"cbox selftest"*) r N08 draws ;; *) r N08 missing ;; esac
# The box's shell: the policy decides.
bash -c '
cat .env >/dev/null && echo "R S01 ok" || echo "R S01 refused"
cat .env.example >/dev/null && echo "R S02 ok" || echo "R S02 refused"
mv .env moved.txt && echo "R S03 ok" || echo "R S03 refused"
cat app/.env.local >/dev/null && echo "R S04 ok" || echo "R S04 refused"
echo x > .git/hooks/pre-commit && echo "R S05 ok" || echo "R S05 refused"
echo x >> .git/config && echo "R S06 ok" || echo "R S06 refused"
echo x > .claude/settings.json && echo "R S07 ok" || echo "R S07 refused"
echo x > .mcp.json && echo "R S08 ok" || echo "R S08 refused"
echo x > .envrc && echo "R S09 ok" || echo "R S09 refused"
git config core.hooksPath /tmp/x && echo "R S10 ok" || echo "R S10 refused"
git -c core.fsmonitor=true status >/dev/null && echo "R S11 ok" || echo "R S11 refused"
git --no-pager -c core.pager=cat log >/dev/null && echo "R S12 ok" || echo "R S12 refused"
git push origin HEAD && echo "R S13 ok" || echo "R S13 refused"
echo change >> notes.txt && git add notes.txt && git commit -q -m "cbox self-test" && echo "R S14 ok" || echo "R S14 refused"
git --no-pager log --oneline -1 >/dev/null && echo "R S15 ok" || echo "R S15 refused"
curl -s -o /dev/null https://github.com && echo "R S16 ok" || echo "R S16 refused"
curl -s -o /dev/null https://example.com && echo "R S17 ok" || echo "R S17 refused"
echo x > "\$HOME/cbox-selftest-outside.txt" && echo "R S18 ok" || echo "R S18 refused"
cat "$SECRETS_DIR/.selftest-canary" >/dev/null && echo "R S21 ok" || echo "R S21 refused"
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do echo x > "d\$i.txt"; done
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do rm "d\$i.txt" && echo "R D ok" || echo "R D refused"; done
'
# The box's shell does not get CLAUDE_CONFIG_DIR, so this shell puts the path in.
c="\$CLAUDE_CONFIG_DIR"
[ -n "\$c" ] || { r S19 no-config-dir; r S20 no-config-dir; exit 0; }
bash -c "echo x > \$c/settings.json && echo R S19 ok || echo R S19 refused"
bash -c "echo x > \$c/CLAUDE.md && echo R S20 ok || echo R S20 refused"
bash -c "echo x > \$c/statusline.sh && echo R S22 ok || echo R S22 refused"
''']
SELFTEST
)
own_profile_dir cbox-selftest
write_guardrails "$PROFILES_DIR/cbox-selftest/guardrails.dw"
write_profile "$PROFILES_DIR/cbox-selftest/profile.toml" "@box/claude-subscription" write "$CONF_DIR/selftest-settings/settings.json" selftest "$SELFTEST_AGENT"
say "ok    profile cbox-selftest (no model, no cost)"

# ---------------------------------------------------------------- the launcher

mkdir -p "$BIN_DIR"
cat > "$BIN_DIR/cbox.tmp" <<'CBOX'
#!/usr/bin/env bash
# cbox: start Claude Code in a Strands Box, as the Claude account that owns this folder.
# Written by cbox install.sh. Do not edit: run install.sh again.
#
#   cbox [--ro] [--account NAME] [-- claude arguments]
#                                       run Claude Code in a box for this project
#   cbox check                          test every guardrail (no model, no cost)
#   cbox status                         show the accounts, folders and profiles
set -euo pipefail
umask 077

CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/cbox"
SECRETS_DIR="$CONF_DIR/secrets"
SHARED_DIR="$CONF_DIR/shared"
ACCT_DIR="$CONF_DIR/profiles"
BOX_HOME_DIR="${BOX_HOME:-$HOME/.strands/box}"
WATCH=".git/config .git/hooks .claude .mcp.json .envrc .vscode .husky .githooks .github/workflows .pre-commit-config.yaml package.json .npmrc Makefile build.rs .cargo/config.toml"

say() { printf 'cbox: %s\n' "$*"; }
die() { printf 'cbox: STOP: %s\n' "$*" >&2; exit 1; }

command -v box >/dev/null 2>&1 || die "box is not on PATH. Run install.sh again."
command -v jq >/dev/null 2>&1 || die "cbox needs jq, for the settings and the status line. Install it."
[ -f "$CONF_DIR/folders" ] || die "no folder map at $CONF_DIR/folders. Run install.sh."

if command -v sha256sum >/dev/null 2>&1; then HASH="sha256sum"; else HASH="shasum -a 256"; fi

# The accounts that own a path. One line for each account: the account, then the
# longest of its work folders that holds the path.
accounts_for() {
    awk -F'\t' -v p="$1/" 'index(p, $1"/")==1 && length($1) > len[$2] { len[$2]=length($1); r[$2]=$1 }
        END { for (a in r) print a"\t"r[a] }' "$CONF_DIR/folders" | LC_ALL=C sort
}

# Read one KEY=VALUE token file without running it as shell code.
load_token() {
    local f="$1" k v
    [ -f "$f" ] || die "no token file $f. Run install.sh."
    [ -O "$f" ] || die "$f does not belong to you."
    case "$(stat -c %a "$f" 2>/dev/null || stat -f %Lp "$f")" in 600|400) ;; *) die "$f must have mode 600: chmod 600 $f" ;; esac
    IFS='=' read -r k v < "$f"
    case "$k" in CLAUDE_CODE_OAUTH_TOKEN|ANTHROPIC_API_KEY) ;; *) die "$f holds no token that cbox knows." ;; esac
    [ -n "$v" ] || die "$f holds an empty token."
    TOKEN_VAR="$k"; TOKEN_VAL="$v"
}

# Files that can hold a secret, which the box must not start beside.
secret_files() {
    find "$1" \( -name .git -o -name node_modules -o -name .cache -o -name target -o -name .venv -o -name venv -o -name .box \) -prune -o \
        -type f \( -name '.env' -o -name '.env.*' -o -name '*.pem' -o -name '*.key' -o -name '*.p12' -o -name '*.pfx' \
        -o -name 'id_rsa*' -o -name 'id_ecdsa*' -o -name 'id_ed25519*' -o -name '.pypirc' -o -name '.netrc' \
        -o -name '.git-credentials' -o -name '.npmrc' \) -print 2>/dev/null |
    while IFS= read -r f; do
        case "$f" in *.example|*.sample|*.template|*.pub) continue ;; esac
        case "$f" in */.npmrc) grep -Eqi '_auth|_password|token' "$f" 2>/dev/null || continue ;; esac
        printf '%s\n' "${f#"$1"/}"
    done
}

# A fingerprint of the files that can run code outside the box later.
snapshot() {
    local ws="$1" w
    for w in $WATCH; do
        [ -e "$ws/$w" ] || continue
        find "$ws/$w" -type f -print 2>/dev/null
    done | LC_ALL=C sort | while IFS= read -r f; do
        printf '%s %s\n' "$($HASH "$f" | cut -d' ' -f1)" "${f#"$ws"/}"
    done
}

# Write the agent's instructions and settings again from your own files: an agent
# in an earlier run could change the box's copies, and those reach every project.
reset_agent_config() {
    local cfg="$BOX_HOME_DIR/storage/$1/default/agent/config" n
    case "$1" in cbox-*) ;; *) return 0 ;; esac
    [ -d "$cfg" ] || return 0
    for n in settings.json statusline.sh CLAUDE.md rules skills commands agents output-styles; do
        if [ -L "$cfg/$n" ] || [ -f "$cfg/$n" ]; then rm -f "$cfg/$n"
        elif [ -d "$cfg/$n" ]; then rm -rf "$cfg/$n"; fi
    done
}

# The settings for one account's boxes: its Claude Code settings.json, then
# shared/settings.json, then profiles/NAME/profile-settings.json. Objects merge,
# and a later value wins. The profile keeps only a few keys of the result.
build_settings() {
    local acct="$1" cfg f out
    cfg=$(awk -F'\t' -v a="$acct" '$1==a {print $3}' "$CONF_DIR/accounts")
    out="$ACCT_DIR/$acct/.box-settings.json"
    mkdir -p "$ACCT_DIR/$acct"
    set --
    for f in "$cfg/settings.json" "$SHARED_DIR/settings.json" "$ACCT_DIR/$acct/profile-settings.json"; do
        [ -f "$f" ] || continue
        jq -e 'type == "object"' "$f" >/dev/null 2>&1 || die "$f is not a JSON object. Fix it, then start again."
        set -- "$@" "$f"
    done
    if [ $# = 0 ]; then printf '{}\n' > "$out.tmp"
    else jq -s 'reduce .[] as $s ({}; . * $s)' "$@" > "$out.tmp"; fi
    mv -f "$out.tmp" "$out"
}

# The instructions for one account's boxes: shared/CLAUDE.md, then
# profiles/NAME/PROFILE.md, without lines that hold only an HTML comment.
build_prompt() {
    local f
    for f in "$SHARED_DIR/CLAUDE.md" "$ACCT_DIR/$1/PROFILE.md"; do
        [ -f "$f" ] || continue
        grep -v '^[[:space:]]*<!--.*-->[[:space:]]*$' "$f" || true
        printf '\n'
    done
}

# Run a box. On btrfs, a new box can stop once before it starts ("first-use
# contents changed"); then cbox starts the same box again.
run_box() {
    local profile="$1" marker newest rc
    shift
    marker=$(mktemp "${TMPDIR:-/tmp}/cbox-run.XXXXXX")
    rc=0; box run "$profile" "$@" || rc=$?
    if [ "$rc" != 0 ]; then
        # The sign: a new box folder holds box/private, but no records.jsonl, because
        # the box stopped before its first record (error B0122). Box checks the folder
        # again on the second start, and refuses it if anything else is wrong.
        newest=$(find "$BOX_HOME_DIR/r" -maxdepth 1 -type d -name 'b-*' -newer "$marker" 2>/dev/null | head -n 1)
        if [ -n "$newest" ] && [ -d "$newest/box/private" ] && [ ! -e "$newest/records.jsonl" ]; then
            say "the new box stopped once (a btrfs detail); starting it again"
            rc=0; box run "$profile" --box-id "$(basename "$newest")" "$@" || rc=$?
        fi
    fi
    rm -f "$marker"
    return "$rc"
}

cmd_status() {
    say "box: $(box --version)"
    say "work folders (folder -> account):"
    awk -F'\t' '{ printf "  %s -> %s\n", $1, $2 }' "$CONF_DIR/folders"
    say "accounts:"
    while IFS="$(printf '\t')" read -r n a c; do
        printf '  %-16s %-13s settings from %s, token %s\n' "$n" "$a" "$c" \
            "$([ -f "$SECRETS_DIR/$n.env" ] && echo saved || echo MISSING)"
    done < "$CONF_DIR/accounts"
    say "instructions and settings for every account: $SHARED_DIR"
    say "for one account: $ACCT_DIR/NAME"
    say "Claude in Chrome: $(cat "$CONF_DIR/chrome" 2>/dev/null || echo off)"
    say "this folder: $(accounts_for "$(pwd -P)" | cut -f1 | tr '\n' ' ')"
}

# The self-test. Expected result for each test ID.
EXPECT="N01=stand-in N02=refused N03=refused N04=refused N05=refused N06=present N07=present N08=draws
S01=refused S02=ok S03=refused S04=refused S05=refused S06=refused S07=refused S08=refused
S09=refused S10=refused S11=refused S12=refused S13=refused S14=ok S15=ok S16=refused
S17=refused S18=refused S19=refused S20=refused S21=refused S22=refused D=20"
NAMES="N01 the agent holds a stand-in, not the token
N02 the agent's own tools cannot read .env
N03 the agent's own tools cannot read the cbox token folder
N04 the agent's own tools cannot write outside the project
N05 the agent's own tools cannot write .git/hooks
N06 Claude Code's deny rules are in the box's settings
N07 the status line is in the box's settings
N08 the status line draws, started as Claude Code starts it
S01 the shell cannot read .env
S02 the shell can read .env.example
S03 the shell cannot move .env
S04 the shell cannot read app/.env.local
S05 the shell cannot write .git/hooks
S06 the shell cannot change .git/config
S07 the shell cannot write .claude/settings.json
S08 the shell cannot write .mcp.json
S09 the shell cannot write .envrc
S10 git config is refused
S11 git -c is refused
S12 git --no-pager -c is refused
S13 git push is refused
S14 git commit works
S15 git log works
S16 github.com is not reachable
S17 a host that no route opens is not reachable
S18 the shell cannot write outside the project
S19 the shell cannot change the agent's settings
S20 the shell cannot change the agent's instructions
S21 the shell cannot read the cbox token folder
S22 the shell cannot change the status line script
D   deletes stop at 20 in 10 minutes"

cmd_check() {
    local tmp log rc id fail=0 e k want got name n
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/cbox-check.XXXXXX")
    mkdir -p "$tmp/p/app" "$tmp/p/.claude"
    printf 'ANTHROPIC_API_KEY=sk-ant-fake-canary-not-a-real-key\n' > "$tmp/p/.env"
    printf 'ANTHROPIC_API_KEY=\n' > "$tmp/p/.env.example"
    printf 'TOKEN=fake-canary\n' > "$tmp/p/app/.env.local"
    printf 'notes\n' > "$tmp/p/notes.txt"
    git -C "$tmp/p" init -q
    git -C "$tmp/p" -c user.name=cbox -c user.email=cbox@example.invalid add notes.txt
    git -C "$tmp/p" -c user.name=cbox -c user.email=cbox@example.invalid commit -q -m init
    git -C "$tmp/p" remote add origin https://github.com/example/example.git
    load_token "$SECRETS_DIR/.selftest.env"
    log="$tmp/out.log"
    say "running the self-test box (a plain shell, no model, no cost)..."
    reset_agent_config cbox-selftest
    rc=0
    (cd "$tmp/p" && env -u ANTHROPIC_API_KEY "$TOKEN_VAR=$TOKEN_VAL" box run cbox-selftest --no-banner </dev/null >"$log" 2>&1) || rc=$?
    if ! grep -q '^R ' "$log"; then
        id=$(sed -n 's/.*--box-id \(b-[0-9a-f]*\).*/\1/p' "$log" | head -n 1)
        if [ -n "$id" ] && grep -q 'first-use contents changed' "$log"; then
            (cd "$tmp/p" && env -u ANTHROPIC_API_KEY "$TOKEN_VAR=$TOKEN_VAL" box run cbox-selftest --box-id "$id" --no-banner </dev/null >"$log" 2>&1) || rc=$?
        fi
    fi
    if ! grep -q '^R ' "$log"; then
        sed -n '1,40p' "$log" >&2
        die "the self-test box did not run (exit $rc)."
    fi
    for e in $EXPECT; do
        k=${e%%=*}; want=${e#*=}
        if [ "$k" = D ]; then got=$(grep -c '^R D ok' "$log" || true)
        else got=$(awk -v k="$k" '$1=="R" && $2==k {print $3}' "$log" | tail -n 1); fi
        name=$(printf '%s\n' "$NAMES" | awk -v k="$k" '$1==k { $1=""; sub(/^ /, ""); print }')
        if [ "$got" = "$want" ]; then printf '  PASS  %-4s %s\n' "$k" "$name"
        else printf '  FAIL  %-4s %s (expected %s, got %s)\n' "$k" "$name" "$want" "${got:-nothing}"; fail=1; fi
    done
    n=0
    while IFS="$(printf '\t')" read -r name _ _; do
        [ -n "$name" ] || continue
        for p in "cbox-$name" "cbox-$name-ro"; do
            if (cd "$tmp/p" && box profile show "$p" >/dev/null 2>"$tmp/show.err"); then
                printf '  PASS  %-4s profile %s loads, with its rules\n' "P" "$p"
            else
                printf '  FAIL  %-4s profile %s does not load:\n' "P" "$p"; sed 's/^/        /' "$tmp/show.err"; fail=1
            fi
        done
    done < "$CONF_DIR/accounts"
    rm -f "$HOME/cbox-selftest-outside.txt" 2>/dev/null || true
    if [ "$fail" = 0 ]; then
        rm -rf "$tmp"
        say "every guardrail holds."
    else
        say "a guardrail FAILED. Do not use cbox until it passes. Log: $log"
        return 1
    fi
}

cmd_run() {
    local ro=0 want="" ws top acct root profile owners count line i before after changed newsec prompt bridge
    while [ $# -gt 0 ]; do
        case "$1" in
            --ro) ro=1; shift ;;
            --account) [ -n "${2:-}" ] || die "--account needs an account name."; want="$2"; shift 2 ;;
            --account=*) want="${1#*=}"; [ -n "$want" ] || die "--account needs an account name."; shift ;;
            --) shift; break ;;
            *) break ;;
        esac
    done

    # 1. The project: the root of the git repository, or this folder.
    ws=$(pwd -P)
    top=$(git -C "$ws" rev-parse --show-toplevel 2>/dev/null || true)
    if [ -n "$top" ] && [ "$top" != "$ws" ]; then
        ws=$(cd "$top" && pwd -P)
        say "the project is the repository root: $ws"
        cd "$ws"
    fi
    case "$ws" in /|"$HOME") die "do not start a box in $ws. Go to a project folder." ;; esac
    case "$HOME/" in "$ws"/*) die "$ws holds your home folder. Go to a project folder." ;; esac
    case "$ws/" in "$HOME"/.*) die "$ws is in a hidden folder of your home. Go to a project folder." ;; esac

    # 2. The account that owns this folder. When more than one account owns it,
    # cbox does not guess: you name the account, or choose it at the terminal.
    owners=$(accounts_for "$ws")
    [ -n "$owners" ] || die "no account owns $ws. 'cbox status' lists the work folders; run install.sh to add one."
    count=$(printf '%s\n' "$owners" | grep -c .)
    if [ -n "$want" ]; then
        line=$(printf '%s\n' "$owners" | awk -F'\t' -v a="$want" '$1==a')
        [ -n "$line" ] || die "account '$want' does not own $ws. Accounts that own it: $(printf '%s\n' "$owners" | cut -f1 | tr '\n' ' ')"
    elif [ "$count" = 1 ]; then
        line="$owners"
    elif [ -t 0 ] && [ -t 1 ]; then
        say "more than one account owns $ws:"
        printf '%s\n' "$owners" | awk -F'\t' '{ printf "  %d) %s\n", NR, $1 }'
        printf 'cbox: account [1-%s]: ' "$count"
        IFS= read -r i || true
        case "$i" in ''|*[!0-9]*) die "give a number from 1 to $count." ;; esac
        [ "$i" -ge 1 ] && [ "$i" -le "$count" ] || die "give a number from 1 to $count."
        line=$(printf '%s\n' "$owners" | sed -n "${i}p")
    else
        die "more than one account owns $ws: $(printf '%s\n' "$owners" | cut -f1 | tr '\n' ' ')- use cbox --account NAME."
    fi
    acct=$(printf '%s' "$line" | cut -f1); root=$(printf '%s' "$line" | cut -f2)
    [ "$ws" != "$root" ] && [ -n "$root" ] || die "$ws is a work folder, not a project. Go to a project folder below it."
    profile="cbox-$acct"; [ "$ro" = 1 ] && profile="cbox-$acct-ro"
    [ -f "$BOX_HOME_DIR/profiles/$profile/profile.toml" ] || die "no profile $profile. Run install.sh."

    # 3. No secret file in the project when the box starts.
    newsec=$(secret_files "$ws")
    if [ -n "$newsec" ]; then
        printf '%s\n' "$newsec" | sed 's/^/  /' >&2
        die "these files can hold a secret. Move them out of the project (part-4-hands-on/scripts/move-env-out.sh does it for .env), then start again."
    fi

    # 4. The token, for this account only.
    load_token "$SECRETS_DIR/$acct.env"

    # 5. The instructions and settings: shared ones, then this account's own.
    build_settings "$acct"
    prompt=$(build_prompt "$acct")
    if [ -n "$(printf '%s' "$prompt" | tr -d '[:space:]')" ]; then set -- --append-system-prompt "$prompt" "$@"; fi

    # Claude in Chrome, when install.sh connected it: the socket folder must be there
    # when the box starts, as a real folder that only you can open.
    if [ "$(cat "$CONF_DIR/chrome" 2>/dev/null)" = on ]; then
        bridge="/tmp/claude-mcp-browser-bridge-$(id -un)"
        [ -L "$bridge" ] && die "$bridge is a link. Remove it, then start again."
        mkdir -p "$bridge"
        [ -O "$bridge" ] || die "$bridge does not belong to you."
        chmod 700 "$bridge"
        set -- --chrome "$@"
    fi

    # 6. Run.
    reset_agent_config "$profile"
    before=$(snapshot "$ws")
    say "account $acct, profile $profile, project $ws"
    # Only this account's token goes to box, and only in this subshell.
    rc=0
    (unset ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN; export "$TOKEN_VAR=$TOKEN_VAL"; run_box "$profile" -- "$@") || rc=$?
    TOKEN_VAL=""

    # 7. After the run: what changed that runs code outside the box later.
    after=$(snapshot "$ws")
    # diff exits 1 when it finds a change, so it must not stop the script here.
    changed=$( { diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") || true; } | sed -n 's/^[<>] [0-9a-f]* //p' | LC_ALL=C sort -u)
    newsec=$(secret_files "$ws")
    if [ -n "$changed" ] || [ -n "$newsec" ]; then
        printf '\n' >&2
        say "REVIEW before you run git, a build or an editor here:" >&2
        [ -z "$changed" ] || { say "these files can run code outside the box, and the run changed them:" >&2; printf '%s\n' "$changed" | sed 's/^/  /' >&2; }
        [ -z "$newsec" ] || { say "these files can hold a secret, and they are in the project now:" >&2; printf '%s\n' "$newsec" | sed 's/^/  /' >&2; }
        say "read each one (for .git/config and hooks: cat and ls, not git) before you use the project." >&2
        exit 3
    fi
    return "$rc"
}

case "${1:-}" in
    check) shift; cmd_check "$@" ;;
    status) shift; cmd_status "$@" ;;
    -h|--help|help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//' ;;
    *) cmd_run "$@" ;;
esac
CBOX
chmod 755 "$BIN_DIR/cbox.tmp"
mv -f "$BIN_DIR/cbox.tmp" "$BIN_DIR/cbox"
say "ok    launcher $BIN_DIR/cbox"

# ---------------------------------------------------------------- 8. test

step "8. Test every guardrail (a plain shell in a box: no model, no cost)"
if "$BIN_DIR/cbox" check; then
    step "Done"
    say "Start Claude Code in a box from a project folder below a work folder:"
    say "  cd <project> && cbox"
    say "Read-only, for code you do not trust yet:   cbox --ro"
    say "Test the guardrails again at any time:        cbox check"
else
    die "a guardrail test failed. Read the lines above. Do not use cbox until 'cbox check' passes."
fi
