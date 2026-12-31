#!/bin/sh
# Compares the tools and engine plugins in Vendor/ with the versions pinned
# in Vendor/fetch.sh, so a build never ships an older one than it names.
# embed-engine.sh runs it before it copies anything. In a Debug build a
# difference is a warning; in any other build it stops the build.
#
#   Scripts/check-engine-versions.sh <folder that holds Vendor/> <configuration>
set -eu

VENDOR="$1/Vendor"
CONFIGURATION_NAME="${2:-}"
PLUGINS="${VENDOR}/providers/registry.opentofu.org"
# terraform-backend-git and jamformer may write to their temporary folder.
TMPDIR="$(mktemp -d)"
export TMPDIR
trap 'rm -rf "${TMPDIR}"' EXIT

LEVEL="error"
[ "${CONFIGURATION_NAME}" = "Debug" ] && LEVEL="warning"
problems=0

problem() {
  echo "${LEVEL}: $1"
  problems=$((problems + 1))
}

# pinned <variable>: its value in fetch.sh
pinned() {
  sed -n "s/^$1=\"\\([^\"]*\\)\".*/\\1/p" "${VENDOR}/fetch.sh"
}

# compare <name> <pinned> <found>
compare() {
  if [ -z "$2" ]; then
    problem "The pinned version of $1 can't be read from Vendor/fetch.sh."
  elif [ "$2" != "$3" ]; then
    problem "$1 in Vendor is ${3:-missing or unreadable}, but Vendor/fetch.sh pins $2. Run Vendor/fetch.sh, then build again."
  fi
}

# plugin <name> <folder> <pinned>: the version is in the archive's name. Every
# arm64 archive is bundled, so an older one next to the pinned one counts too.
plugin() {
  if [ -z "$3" ] || [ ! -f "${PLUGINS}/$2/terraform-provider-$1_$3_darwin_arm64.zip" ]; then
    compare "The $1 plugin" "$3" ""
  fi
  for archive in "${PLUGINS}/$2/"*_darwin_arm64.zip; do
    [ -f "${archive}" ] || continue
    [ "${archive##*/}" = "terraform-provider-$1_$3_darwin_arm64.zip" ] && continue
    problem "Vendor also holds ${archive##*/}, which isn't the version Vendor/fetch.sh pins ($3). Run Vendor/fetch.sh and delete that file, then build again."
  done
}

compare "OpenTofu" "$(pinned OPENTOFU_VERSION)" \
  "$("${VENDOR}/opentofu/bin/tofu" version 2>/dev/null </dev/null | sed -n '1s/^OpenTofu v//p')"
compare "jamformer" "$(pinned JAMFORMER_VERSION)" \
  "$("${VENDOR}/jamformer/jamformer" --version 2>/dev/null </dev/null | sed -n '1s/^jamformer //p')"
compare "terraform-backend-git" "$(pinned BACKEND_GIT_VERSION)" \
  "$("${VENDOR}/terraform-backend-git/terraform-backend-git" version 2>/dev/null </dev/null | sed -n '1s/^v//p')"
plugin jamfplatform jamf/jamfplatform "$(pinned JAMFPLATFORM_VERSION)"
plugin jamfprotect jamf-concepts/jamfprotect "$(pinned JAMFPROTECT_VERSION)"
plugin jamfpro deploymenttheory/jamfpro "$(pinned JAMFPRO_VERSION)"

if [ "${problems}" -gt 0 ] && [ "${LEVEL}" = "error" ]; then
  exit 1
fi
