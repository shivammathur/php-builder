# shellcheck shell=bash
# All package jobs for a series start with the same published build.
published_manifest() {
  local series=$1 manifest tags
  if manifest=$(gh release download "$series" -p "php$series.manifest" -O -); then
    manifest_version "$series" <<< "$manifest" >/dev/null || {
      echo "Invalid published PHP $series manifest" >&2
      return 1
    }
    printf '%s\n' "$manifest"
    return
  fi
  # Only a new series may start without a manifest.
  tags=$(gh release list --limit 100 --json tagName --jq '.[].tagName') || return 1
  ! grep -Fxq "$series" <<< "$tags"
}

# A full build covers every published target. Track each source separately when
# a partial release left different patches or nightly commits on different targets.
planned_builds() {
  local previous=$1 targets=" $2 "
  awk -v targets="$targets" '
    NF {
      if (!index(targets, " " $1 " ")) partial = 1
      version = $2
      revision = sub(/-[0-9]+$/, "", version) ? substr($2, length(version) + 2) + 0 : 0
      key = version SUBSEP $3
      if (!(key in revisions) || revisions[key] < revision) revisions[key] = revision
    }
    END {
      for (key in revisions) {
        split(key, source, SUBSEP)
        n = revisions[key] + !partial
        print source[1] (n ? "-" n : "") (source[2] ? "@" source[2] : "")
      }
    }' <<< "$previous" | sort | paste -sd ' ' -
}

# A new patch or commit starts without a revision.
build_version() {
  local version=$1 commit=$2 candidate
  local -a builds
  read -ra builds <<< "$3"
  for candidate in "${builds[@]}"; do
    [[ $candidate = *"@${commit}" || ( -z $commit && $candidate != *@* ) ]] || continue
    candidate=${candidate%@*}
    if [[ $candidate = "$version" || $candidate = "$version"-[0-9]* ]]; then
      printf '%s\n' "$candidate"
      return
    fi
  done
  printf '%s\n' "$version"
}

# Print the upstream version for the log, without the package revision.
manifest_version() {
  local series=$1 target patch commit upstream
  local -A seen=()
  local -a stable=() nightly=()
  while read -r target patch commit; do
    [[ $target =~ ^([0-9]+\.[0-9]+)(-zts)?(-asan)?\+(ubuntu|debian)[0-9]+(\.[0-9]+)?(_arm64)?$ &&
       ${BASH_REMATCH[1]} = "$series" && ! ${seen[$target]+set} ]] || return 1
    seen[$target]=1
    [[ $patch = "$series".* && $patch =~ ^([0-9]+\.[0-9]+\.[0-9]+((alpha|beta|RC)[0-9]+)?(-dev)?)(-[1-9][0-9]*)?$ ]] || return 1
    upstream=${BASH_REMATCH[1]}
    if [[ $upstream =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      [[ -z $commit ]] || return 1
      stable+=("php-$upstream")
    else
      [[ $commit =~ ^[0-9a-f]{40}$ ]] || return 1
      nightly+=("$upstream")
    fi
  done
  if (( ${#stable[@]} )); then
    printf '%s\n' "${stable[@]}" | sort -V | tail -1
  elif (( ${#nightly[@]} )); then
    printf '%s\n' "${nightly[@]}" | sort -V | tail -1
  else
    return 1
  fi
}
