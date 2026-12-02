#!/bin/bash

set -e

usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Options:
  -h    Show this help
  -C    Cleanup and purge obsolete packages
EOF
    exit 1
}

logger() {
  local fd line severity reset color

  fd="${1}"
  severity="${2}"
  reset=
  color=

  if [ -n "${TERM}" ]; then
    reset="\e[0m"
    case "${severity}" in
    error)
      color="\e[0;91m"
      ;;
    warn)
      color="\e[0;93m"
      ;;
    debug)
      color="\e[0;96m"
      ;;
    data)
      color="\e[0;95m"
      ;;
    *)
      color="\e[0;94m"
      ;;
    esac
  fi

  while IFS= read -r line; do
    if [ "${fd}" = "out" ]; then
      printf "${color}%-6s${reset}| %s\n" "${severity}" "${line}" >&1
    elif [ "${fd}" = "err" ]; then
      printf "${color}%-6s${reset}| %s\n" "${severity}" "${line}" >&2
    fi
  done
}

log() {
  echo "$@" | logger "out" ""
}

log_debug() {
  echo "$@" | logger "out" "debug"
}

log_info() {
  echo "$@" | logger "out" "info"
}

log_data() {
  echo "$@" | logger "out" "data"
}

log_error() {
  echo "$@" | logger "err" "error"
}

log_warn() {
  echo "$@" | logger "err" "warn"
}

overwrite() {
  local data="$(echo -n ${@})" # trim
  if [ -n "${data}" ]; then
    echo -e "\r\033[1A\033[0K${data}"
  fi
}

next_release() {
  local release=

  case "${1}" in
  wheezy)
    release="jessie"
    ;;
  jessie)
    release="stretch"
    ;;
  stretch)
    release="buster"
    ;;
  buster)
    release="bullseye"
    ;;
  bullseye)
    release="bookworm"
    ;;
  bookworm)
    release="trixie"
    ;;
  esac
  printf "${release}"
}

next_repository() {
  local repository="deb"

  case "${1}" in
  wheezy|jessie|stretch)
    repository="archive"
    ;;
  esac
  printf "${repository}"
}

update_sources() {
  local previous_release=$(lsb_release --short --codename)
  local release=$(next_release "${previous_release}")
  local repository=$(next_repository "${previous_release}")

  if [ -n "${release}" ]; then
    log_info "Updating Debian sources from ${previous_release} to ${release} (with ${repository}.debian.org)"

    if [ ! -d "/etc/apt/mirrors" ]; then
      mkdir -p "/etc/apt/mirrors"
    fi
    if [ ! -f "/etc/apt/mirrors/debian.list" ]; then
      log_debug "Adding apt mirror (debian)"
      echo "https://${repository}.debian.org/debian" >/etc/apt/mirrors/debian.list
    fi
    if [ ! -f "/etc/apt/mirrors/debian-security.list" ]; then
      log_debug "Adding apt mirror (debian-security)"
      echo "https://${repository}.debian.org/debian-security" >/etc/apt/mirrors/debian-security.list
    fi

    if [ "$(lsb_release -rs)" -gt 11 ]; then
      log_debug "Switching to deb822 apt sources format"
      cat <<EOF >/etc/apt/sources.list.d/debian.sources
Types: deb
URIs: mirror+file:///etc/apt/mirrors/debian.list
Suites: ${release} ${release}-updates
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: mirror+file:///etc/apt/mirrors/debian-security.list
Suites: ${release}-security
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF

      if [ -f "/etc/apt/sources.list" ]; then
        rm -f "/etc/apt/sources.list"
      fi
    fi

    for i in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources ; do
      if [ -f "${i}" ] && grep -q "${previous_release}" "${i}"; then
        log_debug "Updating Debian sources from ${i}"
        sed -i -E "s/${previous_release}/${release}/g" "${i}"
        sed -i -E "s/archive\.debian\.org/${repository}.debian.org/g" "${i}"
        if [ "${i}" = '/etc/apt/sources.list' ]; then
          if [ "${release}" = "bullseye" ]; then
            log_debug "Updating Debian sources for ${release} from ${i}"
            sed -i -E "s#security ${release}/updates#security ${release}-security#" "${i}"
          elif [ "${release}" = "bookworm" ]; then
            log_debug "Updating Debian sources for ${release} from ${i}"
            sed -i -E 's/non-free$/non-free non-free-firmware/' "${i}"
          fi
        fi
      fi
    done
  else
    log_warn "Not updating Debian sources, next release does not exists"
  fi
}

update_packages() {
  log_info "Updating packages..."
  apt \
    -qq \
    -o 'Apt::Cmd::Disable-Script-Warning=true' \
    update | logger "out" "info2"
}

upgrade_packages() {
  for cmd in upgrade full-upgrade; do
    log_info "Upgrading packages (${cmd})..."
    echo
    apt \
      -qq -y \
      -o 'Dpkg::Options::=--force-confdef' \
      -o 'Dpkg::Options::=--force-confold' \
      -o 'Apt::Cmd::Disable-Script-Warning=true' \
      -o 'Dpkg::Progress-Fancy=0' \
      -o 'Dpkg::Use-Pty=0' \
      "${cmd}" |
      while read line; do
        overwrite "${line}"
      done
    if [ "${?}" != 0 ]; then
      log_error "Upgrade failed, check errors..."
      exit 1
    fi
  done
}

install_packages() {
  log_info "Installing package(s) (${@})..."
  echo
  apt \
    -qq -y \
    -o 'Apt::Cmd::Disable-Script-Warning=true' \
    -o 'Dpkg::Progress-Fancy=0' \
    -o 'Dpkg::Use-Pty=0' \
    install ${@} |
    while read line; do
      overwrite "${line}"
    done
}

purge_packages() {
  log_info "Purging package(s) (${@})..."
  echo
  apt \
    -qq -y \
    -o 'Apt::Cmd::Disable-Script-Warning=true' \
    -o 'Dpkg::Progress-Fancy=0' \
    -o 'Dpkg::Use-Pty=0' \
    purge ${@} |
    while read line; do
      overwrite "${line}"
    done
}

clean_orphaned() {
  log_info "Removing obsolete packages..."
  echo
  apt \
    -qq -o 'Apt::Cmd::Disable-Script-Warning=true' list '?installed ?obsolete' |
    cut -d '/' -f1 |
    xargs apt \
      -qq -y \
      -o 'Apt::Cmd::Disable-Script-Warning=true' \
      -o 'Dpkg::Progress-Fancy=0' \
      -o 'Dpkg::Use-Pty=0' \
      purge |
    while read line; do
      overwrite "${line}"
    done
  log_info "Removing no longer used packages..."
  echo
  apt \
    -qq -y \
    -o 'Apt::Cmd::Disable-Script-Warning=true' \
    -o 'Dpkg::Progress-Fancy=0' \
    -o 'Dpkg::Use-Pty=0' \
    --purge autoremove |
    while read line; do
      overwrite "${line}"
    done
}

cleanup() {
  local packages=
  # Old PHP5 packages
  packages="${packages} $(dpkg -l 'php5-*' 2>/dev/null | grep '^ii' | tr -s ' ' | cut -d ' ' -f2 | xargs)"
  # Not fully removed packages
  packages="${packages} $(dpkg -l 2>/dev/null | grep '^rc' | tr -s ' ' | cut -d ' ' -f2 | xargs)"

  packages="$(echo -n "${packages}" | sed -E 's/^\s+//;s/\s+$//')"
  if [ -n "${packages}" ]; then
    purge_packages ${packages}
  fi
}

CLEANUP=0

export DEBIAN_FRONTEND=noninteractive
export UCF_FORCE_CONFFOLD=1
#export DPKG_DEBUG=77777
#export DPKG_MAINTSCRIPT_DEBUG=1

while getopts ":hC" opt; do
    case "$opt" in
        h)
            usage
            ;;
        C)
            CLEANUP=1
            ;;
        \?)
            echo "Error: unknown option -${OPTARG}"
            usage
            ;;
    esac
done

prelease=$(lsb_release --short --codename)
nrelease=$(next_release "${prelease}")

while [ -n "${nrelease}" ]; do
  update_sources
  update_packages
  upgrade_packages

  prelease=$(lsb_release --short --codename)
  nrelease=$(next_release "${prelease}")
done

if [ -z "${next_release}" ]; then
  upgrade_packages
fi

if [ "${CLEANUP}" = 1 ]; then
    cleanup
    clean_orphaned
else
    log_info "For a complete cleanup, rerun with the -C option."
fi

exit 0
