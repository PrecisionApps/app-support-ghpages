#!/bin/sh
# The Signalman bridge installer.
#
#   curl -fsSL https://signalman-relay.kaanyildiz-iosdev.workers.dev/install.sh | sh
#
# What it does, in this order, and nothing else:
#   1. reads the release manifest (releases/latest.json) from the address this script came from;
#   2. uses Node 22 or newer if this machine has one; otherwise downloads Node from nodejs.org into
#      ~/.signalman/runtime and checks it against nodejs.org's SHASUMS256.txt (a Node you have is never touched);
#   3. downloads the bridge archive and checks its SHA-256 against the manifest before unpacking anything;
#   4. puts the bridge in ~/.signalman/versions/<version> and points ~/.signalman/current at it;
#   5. writes a `signalman` launcher into ~/.local/bin (and says so if that folder is not on your PATH);
#   6. hands over to `signalman install`: a service of your own account (launchd on macOS, systemd on Linux) that
#      starts at login and again whenever it stops, the agents it found, and the pairing code for your phone.
# No sudo. Nothing outside ~/.signalman, ~/.local/bin and the one service file. Running it again updates in place and
# keeps your keys and pairings. `signalman update` does the same later and also checks the release signature.
#
# Options, after `sh -s --`:
#   --no-service   install the program and the launcher only; start it yourself (signalman start, or signalman install)
#   anything else  is passed to `signalman install` (for example --port 47601, --listen lan)
# Environment: SIGNALMAN_HOME (default ~/.signalman), SIGNALMAN_ORIGIN (where releases come from),
#   SIGNALMAN_NODE_DIST (a mirror of https://nodejs.org/dist).
#
# Licence of the bridge: FSL-1.1-MIT. This script reads the same way it runs: everything is in main() below.

set -eu

DEFAULT_ORIGIN=https://signalman-relay.kaanyildiz-iosdev.workers.dev
NODE_LINE=24          # the Node release line fetched when none is found (Long Term Support)

say() { printf '%s\n' "$*"; }
die() {
  printf '\nsignalman install: %s\n' "$*" >&2
  if [ -n "${TMP_DIR:-}" ]; then rm -rf "$TMP_DIR"; fi
  # A state folder this run made, and left empty, goes too: nothing was installed.
  if [ "${SM_HOME_MADE:-0}" = 1 ]; then rmdir "$SM_HOME" 2>/dev/null || true; fi
  exit 1
}
has() { command -v "$1" >/dev/null 2>&1; }

fetch() {   # <url> <file>
  if has curl; then curl -fsSL --retry 2 --connect-timeout 20 -o "$2" "$1"
  elif has wget; then wget -q -O "$2" "$1"
  else die "neither curl nor wget is here, and one of them is needed to download. Nothing was installed."
  fi
}

sha256_of() {   # <file>
  if has sha256sum; then sha256sum "$1" | cut -d ' ' -f 1
  elif has shasum; then shasum -a 256 "$1" | cut -d ' ' -f 1
  elif has openssl; then openssl dgst -sha256 "$1" | sed 's/^.*= *//'
  else die "no SHA-256 tool (sha256sum, shasum or openssl) is here, so nothing could be checked. Nothing was installed."
  fi
}

# A string or number field of the flat release manifest, one field per line.
field() { sed -n "s/^[[:space:]]*\"$2\":[[:space:]]*\"\{0,1\}\([^\",]*\)\"\{0,1\},\{0,1\}[[:space:]]*\$/\1/p" "$1" | head -n 1; }
shq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
jstr() { printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')"; }
# A path as the person reads it: ~ for their home.
disp() { case $1 in "$HOME"/*) printf '~/%s' "${1#"$HOME"/}" ;; *) printf '%s' "$1" ;; esac; }

# Node 22 or newer: Signalman's own (an earlier install), then the one on PATH. Sets NODE and NODE_VERSION.
find_node() {
  for candidate in "$SM_HOME/runtime/current/bin/node" "$(command -v node 2>/dev/null || true)"; do
    [ -n "$candidate" ] && [ -x "$candidate" ] || continue
    v=$("$candidate" -p 'process.versions.node' 2>/dev/null) || continue
    major=${v%%.*}
    case $major in '' | *[!0-9]*) continue ;; esac
    if [ "$major" -ge "$MIN_MAJOR" ]; then NODE=$candidate; NODE_VERSION=$v; return 0; fi
    OLD_NODE="$(disp "$candidate") is Node $v"
  done
  return 1
}

usage() {
  say "Signalman bridge installer: curl -fsSL $DEFAULT_ORIGIN/install.sh | sh"
  say "  sh -s -- --no-service     install the program and the launcher only"
  say "  sh -s -- <options>        anything else goes to 'signalman install' (for example --port 47601)"
  say "Environment: SIGNALMAN_HOME, SIGNALMAN_ORIGIN, SIGNALMAN_NODE_DIST. The script's own comments say what it does."
}

main() {
  SERVICE=1
  n=$#
  i=0
  while [ "$i" -lt "$n" ]; do
    a=$1
    shift
    i=$((i + 1))
    case $a in
      --no-service) SERVICE=0 ;;
      -h | --help) usage; return 0 ;;
      *) set -- "$@" "$a" ;;
    esac
  done

  [ -n "${HOME:-}" ] || die "HOME is not set, so there is nowhere to install. Nothing was installed."
  ORIGIN=${SIGNALMAN_ORIGIN:-$DEFAULT_ORIGIN}
  ORIGIN=${ORIGIN%/}
  SM_HOME=${SIGNALMAN_HOME:-$HOME/.signalman}
  case $SM_HOME in /*) ;; *) SM_HOME=$(pwd)/$SM_HOME ;; esac
  BIN_DIR=$HOME/.local/bin
  NODE_DIST=${SIGNALMAN_NODE_DIST:-https://nodejs.org/dist}
  NODE_DIST=${NODE_DIST%/}
  has tar || die "tar is needed to unpack the bridge. Nothing was installed."
  has gzip || die "gzip is needed to unpack the bridge. Nothing was installed."

  case $(uname -s) in
    Darwin) OS=darwin; KIND="this Mac" ;;
    Linux) OS=linux; KIND="this Linux machine" ;;
    *) die "this installer knows macOS and Linux; this is $(uname -s). Nothing was installed." ;;
  esac
  case $(uname -m) in
    x86_64 | amd64) ARCH=x64 ;;
    arm64 | aarch64) ARCH=arm64 ;;
    *) die "there is no Node build for $(uname -m) to fetch. Install Node 22 or newer yourself and run this again. Nothing was installed." ;;
  esac
  # A shell running under Rosetta on Apple silicon reports x86_64; the machine is arm64.
  if [ "$OS" = darwin ] && [ "$ARCH" = x64 ] && [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)" = 1 ]; then ARCH=arm64; fi
  LIBC=
  if [ "$OS" = linux ] && { ldd --version 2>&1 | grep -qi musl || ls /lib/ld-musl-* >/dev/null 2>&1; }; then LIBC=-musl; fi

  say "Signalman bridge installer, for $KIND ($OS-$ARCH$LIBC)."
  SM_HOME_MADE=0
  if [ ! -d "$SM_HOME" ]; then SM_HOME_MADE=1; fi
  mkdir -p "$SM_HOME"
  chmod 700 "$SM_HOME"
  TMP_DIR=$(mktemp -d "$SM_HOME/.install.XXXXXX") || die "could not make a working folder in $SM_HOME. Nothing was installed."
  trap 'rm -rf "$TMP_DIR"' EXIT
  trap 'rm -rf "$TMP_DIR"; if [ "$SM_HOME_MADE" = 1 ]; then rmdir "$SM_HOME" 2>/dev/null; fi; exit 1' INT TERM

  # ---- What will be installed --------------------------------------------------------------------------------
  MANIFEST=$TMP_DIR/latest.json
  fetch "$ORIGIN/releases/latest.json" "$MANIFEST" || die "could not read $ORIGIN/releases/latest.json. Check this machine's connection. Nothing was installed."
  VERSION=$(field "$MANIFEST" version)
  FILE=$(field "$MANIFEST" file)
  SHA=$(field "$MANIFEST" sha256)
  SIZE=$(field "$MANIFEST" size)
  MIN_NODE=$(field "$MANIFEST" minNode)
  case $VERSION in '' | *[!0-9.]*) die "the release manifest at $ORIGIN names no version. Nothing was installed." ;; esac
  [ "$FILE" = "signalman-bridge-$VERSION.tar.gz" ] || die "the release manifest names an archive ($FILE) that is not version $VERSION. Nothing was installed."
  printf '%s' "$SHA" | grep -Eq '^[0-9a-f]{64}$' || die "the release manifest carries no SHA-256 for $FILE. Nothing was installed."
  case $SIZE in '' | *[!0-9]*) die "the release manifest carries no size for $FILE. Nothing was installed." ;; esac
  MIN_MAJOR=${MIN_NODE%%.*}
  case $MIN_MAJOR in '' | *[!0-9]*) MIN_MAJOR=22 ;; esac

  NODE=
  NODE_VERSION=
  OLD_NODE=
  NODE_BUILD=
  if ! find_node; then
    SUMS_URL=$NODE_DIST/latest-v$NODE_LINE.x/SHASUMS256.txt
    fetch "$SUMS_URL" "$TMP_DIR/SHASUMS256.txt" || die "no Node $MIN_MAJOR or newer is here, and $SUMS_URL could not be read to fetch one. Nothing was installed."
    if [ "$OS" = darwin ] || has xz; then EXT=tar.xz; else EXT=tar.gz; fi
    LINE=$(grep -E "^[0-9a-f]{64}  node-v$NODE_LINE\\.[0-9]+\\.[0-9]+-$OS-$ARCH$LIBC\\.$EXT\$" "$TMP_DIR/SHASUMS256.txt" | head -n 1 || true)
    [ -n "$LINE" ] || die "nodejs.org has no Node $NODE_LINE build for $OS-$ARCH$LIBC. Install Node 22 or newer with your package manager and run this again. Nothing was installed."
    NODE_SHA=${LINE%% *}
    NODE_FILE=${LINE##* }
    NODE_BUILD=${NODE_FILE%."$EXT"}
  fi

  say ""
  say "This will:"
  say "  - download $FILE ($((SIZE / 1024)) KB) from $ORIGIN and check its SHA-256 against the release manifest"
  if [ -n "$NODE" ]; then
    say "  - run it with Node $NODE_VERSION at $NODE"
  else
    say "  - download Node from nodejs.org ($NODE_FILE) into $(disp "$SM_HOME/runtime") and check it against nodejs.org's SHASUMS256.txt"
    if [ -n "$OLD_NODE" ]; then say "    ($OLD_NODE, older than $MIN_MAJOR; it is left as it is)"; else say "    (no Node is on this PATH; nothing of yours is changed)"; fi
  fi
  say "  - put the bridge in $(disp "$SM_HOME/versions/$VERSION") and point $(disp "$SM_HOME/current") at it"
  say "  - write the launcher $(disp "$BIN_DIR/signalman")"
  if [ "$SERVICE" = 1 ]; then
    say "  - run 'signalman install': a service of your account that starts at login and again whenever it stops,"
    say "    the agents found here and what each can do, then the pairing code for your phone"
  fi
  say "No sudo. Keys and pairings already in $(disp "$SM_HOME") are kept."
  say ""

  # ---- The bridge, checked before anything is installed -------------------------------------------------------
  say "Downloading $FILE ..."
  fetch "$ORIGIN/releases/$FILE" "$TMP_DIR/$FILE" || die "could not download $ORIGIN/releases/$FILE. Nothing was installed."
  GOT=$(sha256_of "$TMP_DIR/$FILE")
  [ "$GOT" = "$SHA" ] || die "$FILE does not match the release manifest (its SHA-256 is $GOT; the manifest says $SHA). Nothing was unpacked or installed."
  GOT_SIZE=$(wc -c < "$TMP_DIR/$FILE" | tr -d ' ')
  [ "$GOT_SIZE" = "$SIZE" ] || die "$FILE is $GOT_SIZE bytes; the release manifest says $SIZE. Nothing was installed."
  say "  SHA-256 and size match the release manifest."
  mkdir "$TMP_DIR/unpack"
  gzip -dc "$TMP_DIR/$FILE" | tar -xmf - -C "$TMP_DIR/unpack"
  [ -f "$TMP_DIR/unpack/signalman-bridge-$VERSION/bin/signalman.mjs" ] || die "$FILE does not hold the bridge. Nothing was installed."

  # ---- Node, when there is none ------------------------------------------------------------------------------
  if [ -z "$NODE" ]; then
    say "Downloading $NODE_FILE ..."
    fetch "$NODE_DIST/latest-v$NODE_LINE.x/$NODE_FILE" "$TMP_DIR/$NODE_FILE" || die "could not download $NODE_FILE from $NODE_DIST. Nothing was installed."
    GOT=$(sha256_of "$TMP_DIR/$NODE_FILE")
    [ "$GOT" = "$NODE_SHA" ] || die "$NODE_FILE does not match nodejs.org's SHASUMS256.txt (its SHA-256 is $GOT; nodejs.org says $NODE_SHA). Nothing was installed."
    say "  SHA-256 matches nodejs.org's SHASUMS256.txt."
    mkdir "$TMP_DIR/node"
    if [ "$EXT" = tar.gz ]; then gzip -dc "$TMP_DIR/$NODE_FILE" | tar -xmf - -C "$TMP_DIR/node" "$NODE_BUILD/bin/node" "$NODE_BUILD/LICENSE"
    elif [ "$OS" = darwin ]; then tar -xmf "$TMP_DIR/$NODE_FILE" -C "$TMP_DIR/node" "$NODE_BUILD/bin/node" "$NODE_BUILD/LICENSE"
    else xz -dc "$TMP_DIR/$NODE_FILE" | tar -xmf - -C "$TMP_DIR/node" "$NODE_BUILD/bin/node" "$NODE_BUILD/LICENSE"
    fi
    NODE_VERSION=$("$TMP_DIR/node/$NODE_BUILD/bin/node" -p 'process.versions.node' 2>/dev/null) || die "the Node that was downloaded does not run on this machine. Nothing was installed."
    mkdir -p "$SM_HOME/runtime"
    rm -rf "${SM_HOME:?}/runtime/$NODE_BUILD"
    mv "$TMP_DIR/node/$NODE_BUILD" "$SM_HOME/runtime/$NODE_BUILD"
    ln -sfn "$NODE_BUILD" "$SM_HOME/runtime/current"
    for d in "$SM_HOME"/runtime/node-*; do
      if [ -d "$d" ] && [ "${d##*/}" != "$NODE_BUILD" ]; then rm -rf "$d"; fi
    done
    NODE=$SM_HOME/runtime/current/bin/node
    say "  Node $NODE_VERSION is in $(disp "$SM_HOME/runtime/$NODE_BUILD")."
  fi

  # ---- Into place -----------------------------------------------------------------------------------------
  OLD=
  if [ -L "$SM_HOME/current" ]; then OLD=$(readlink "$SM_HOME/current"); OLD=${OLD##*/}; fi
  mkdir -p "$SM_HOME/versions"
  if [ -d "$SM_HOME/versions/$VERSION" ]; then mv "$SM_HOME/versions/$VERSION" "$TMP_DIR/replaced"; fi
  mv "$TMP_DIR/unpack/signalman-bridge-$VERSION" "$SM_HOME/versions/$VERSION"
  SM_HOME_MADE=0
  # The version that was in use stays beside the new one, for `signalman update --rollback`.
  PREVIOUS=
  if [ -n "$OLD" ] && [ "$OLD" != "$VERSION" ] && [ -d "$SM_HOME/versions/$OLD" ]; then
    PREVIOUS=$OLD
    ln -sfn "versions/$PREVIOUS" "$SM_HOME/previous"
  elif [ -L "$SM_HOME/previous" ]; then
    PREVIOUS=$(readlink "$SM_HOME/previous")
    PREVIOUS=${PREVIOUS##*/}
    if [ "$PREVIOUS" = "$VERSION" ] || [ ! -d "$SM_HOME/versions/$PREVIOUS" ]; then rm -f "$SM_HOME/previous"; PREVIOUS=; fi
  fi
  ln -sfn "versions/$VERSION" "$SM_HOME/current"
  for d in "$SM_HOME"/versions/*; do
    v=${d##*/}
    if [ -d "$d" ] && [ "$v" != "$VERSION" ] && [ "$v" != "$PREVIOUS" ]; then rm -rf "$d"; fi
  done
  say "  Signalman bridge $VERSION is in $(disp "$SM_HOME/versions/$VERSION")${PREVIOUS:+ ($PREVIOUS kept for signalman update --rollback)}."

  # ---- The launcher ------------------------------------------------------------------------------------------
  LAUNCHER=$BIN_DIR/signalman
  # Folders made here are noted, so `signalman uninstall` can take them away again if nothing else is in them.
  CREATED=
  for d in "$HOME/.local" "$BIN_DIR"; do
    if [ ! -d "$d" ]; then CREATED="$CREATED$(jstr "$d")
"; fi
  done
  mkdir -p "$BIN_DIR"
  if [ -e "$LAUNCHER" ] || [ -L "$LAUNCHER" ]; then
    grep -q '^# Signalman launcher' "$LAUNCHER" 2>/dev/null || die "$LAUNCHER exists and is not Signalman's launcher, so it was left as it is. The bridge is in $SM_HOME/current; move that file aside and run this again."
  fi
  {
    say '#!/bin/sh'
    say '# Signalman launcher, written by the Signalman installer ("signalman uninstall" removes it). It runs the'
    say '# installed bridge with its Node.'
    say "SIGNALMAN_HOME=\${SIGNALMAN_HOME:-$(shq "$SM_HOME")}"
    say 'export SIGNALMAN_HOME'
    say "node=$(shq "$SM_HOME/runtime/current/bin/node")"
    say "[ -x \"\$node\" ] || node=$(shq "$NODE")"
    say '[ -x "$node" ] || node=$(command -v node 2>/dev/null) || true'
    say "[ -n \"\$node\" ] || { echo 'signalman: there is no Node to run it with. Run the installer again: curl -fsSL $ORIGIN/install.sh | sh' >&2; exit 1; }"
    say "exec \"\$node\" $(shq "$SM_HOME/current/bin/signalman.mjs") \"\$@\""
  } > "$TMP_DIR/launcher"
  chmod 755 "$TMP_DIR/launcher"
  mv -f "$TMP_DIR/launcher" "$LAUNCHER"
  if [ -f "$SM_HOME/install.json" ]; then
    CREATED="$CREATED$(sed -n '/"created": \[/,/\]/p' "$SM_HOME/install.json" | sed -n 's/^ *\("[^"]*"\),\{0,1\}$/\1/p')"
  fi
  CREATED=$(printf '%s\n' "$CREATED" | sed '/^$/d' | sort -u | awk 'NR > 1 { printf ",\n" } { printf "    %s", $0 } END { if (NR) printf "\n" }')
  {
    say '{'
    say "  \"origin\": $(jstr "$ORIGIN"),"
    say "  \"launcher\": $(jstr "$LAUNCHER"),"
    say "  \"node\": $(jstr "$NODE"),"
    say "  \"version\": $(jstr "$VERSION"),"
    say "  \"installedAt\": $(jstr "$(date -u +%Y-%m-%dT%H:%M:%SZ)"),"
    if [ -n "$CREATED" ]; then say '  "created": ['; say "$CREATED"; say '  ]'; else say '  "created": []'; fi
    say '}'
  } > "$SM_HOME/install.json"
  chmod 600 "$SM_HOME/install.json"
  say "  The launcher is $(disp "$LAUNCHER")."
  case ":${PATH:-}:" in
    *":$BIN_DIR:"*) ;;
    *)
      say ""
      say "$(disp "$BIN_DIR") is not on your PATH, so typing 'signalman' will not find it yet. Add it once, in your shell's"
      say "startup file (~/.zshrc, ~/.bashrc or ~/.profile):"
      say "  export PATH=\"\$HOME/.local/bin:\$PATH\""
      say "Until then, run it as $(disp "$LAUNCHER")"
      ;;
  esac

  rm -rf "$TMP_DIR"
  trap - EXIT INT TERM
  if [ "$SERVICE" = 0 ]; then
    say ""
    say "Installed, not started (--no-service). Run it in a terminal you keep open with: signalman start"
    say "or set it up as a service of your account with: signalman install"
    return 0
  fi
  say ""
  # The pairing code is confirmed by typing y, so `signalman install` reads the terminal, not this script's pipe.
  if (: < /dev/tty) 2>/dev/null; then exec "$LAUNCHER" install "$@" < /dev/tty; fi
  exec "$LAUNCHER" install "$@"
}

main "$@"
