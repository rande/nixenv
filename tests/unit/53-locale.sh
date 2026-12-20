#!/usr/bin/env bash
# CORE-04: nixenv.sh compares bytes in its name/path checks, whatever the
# locale. Bash 3.2 (macOS) matches bracket ranges by collation, and in
# en_US.UTF-8 [a-z] also matches 'N' — CI on macOS accepted
# PROXY_NIP_DOMAIN=127.0.0.1.NIP.io. Linux's bash 5 compares ranges as ASCII
# by default, so there this test checks the locale handling itself.
source "$(dirname "$0")/../lib.sh"

# Run a snippet in a fresh bash that sources nixenv.sh under a given locale.
under() { local lc="$1"; shift; LC_ALL="$lc" LANG= bash -c 'source "$1"; shift; eval "$*"' _ "$NIXENV_SH" "$@"; }

# en_US.UTF-8 is the case that broke (macOS); it is not installed everywhere.
locales="C.UTF-8"
locale -a 2>/dev/null | grep -qiE "^en_US\.utf-?8$" && locales="en_US.UTF-8 $locales"
for lc in $locales; do
  assert_eq "$(under "$lc" 'printf "%s|%s|%s" "${LC_ALL-unset}" "$LC_COLLATE" "$LANG"')" \
    "unset|C|$lc" "$lc: LC_ALL moves to LANG, collation is C"
  under "$lc" 'PROXY_NIP_DOMAIN=127.0.0.1.NIP.io proxy_nip_domain' >/dev/null \
    && fail "$lc: an uppercase PROXY_NIP_DOMAIN must be refused"
  assert_eq "$(under "$lc" 'PROXY_NIP_DOMAIN=127.0.0.1.nip.io proxy_nip_domain')" "127.0.0.1.nip.io" \
    "$lc: a lowercase PROXY_NIP_DOMAIN is kept"
  under "$lc" 'valid_project_name café' >/dev/null 2>&1 && fail "$lc: a non-ASCII project name must be refused"
  under "$lc" 'valid_project_name my-App_1' >/dev/null 2>&1 || fail "$lc: an ASCII project name must pass"
done

# No LC_ALL: the user's LANG is left alone, only collation changes.
assert_eq "$(LC_ALL= LANG=C.UTF-8 bash -c 'source "$1"; printf "%s|%s" "$LANG" "$LC_COLLATE"' _ "$NIXENV_SH")" \
  "C.UTF-8|C" "without LC_ALL only LC_COLLATE is set"
true
