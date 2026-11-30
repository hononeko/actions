#!/usr/bin/env bash
# Writes the Markdown release notes for the commits since the last release, grouped by Conventional Commit type:
#
#   💥 Breaking changes   a "!" in the header, or a BREAKING CHANGE: footer (the version action's major rule)
#   🚀 Features           feat
#   🐛 Bug fixes          fix
#   ⚡ Performance        perf
#   👷 CI                 ci
#   ⬆️ Dependencies       chore(deps) / build(deps)
#   📦 Other changes      every other type, docs: and test: included
#
# Renders BREAKING CHANGE:, Upgrade:, and Release-Note: body trailers under their bullet. Each entry links its pull
# request from the " (#N)" a squash merge ends its subject with; otherwise (a rebase merge) it is looked up on GitHub
# when GH_TOKEN is set, and a commit that didn't come from a PR links itself.
#
# Usage: release-notes.sh <previous-tag> [ref] [tag] [change-path]
#   previous-tag                    the last release's tag; empty for the first release (every commit up to ref)
#   ref                             the commit being released (default HEAD)
#   tag                             the release's own tag, for the Full Changelog link (default: ref's short commit)
#   change-path                     only commits that change something under this path; empty for every commit
#   GITHUB_REPOSITORY               owner/repo for the PR lookup and links (default: from the origin remote)
#   GH_TOKEN                        enables the PR lookup for subjects without "(#N)"
#   RELEASE_NOTES_EXCLUDE           newline- or comma-separated Conventional Commit types or type(scope) patterns to omit
#                                   (breaking changes are never excluded)
#   RELEASE_NOTES_FORMAT            "friendly" (default) or "raw"
#   RELEASE_NOTES_STRIP_PATTERN     POSIX ERE removed globally from commit descriptions before formatting
#   RELEASE_NOTES_SCOPE_LABELS      newline-separated `scope: Display Label` mappings for friendly format
#   RELEASE_NOTES_SORT_BY_SCOPE     "true" to sort within each section by displayed scope, "false" (default)
#   RELEASE_NOTES_COLLAPSE_SECTIONS newline- or comma-separated section keys (features, fixes, perf, ci, deps, others)
set -euo pipefail

fail() {
  echo "::error title=release-notes::$1" >&2
  exit 1
}

prev_tag=${1-}
ref=${2:-HEAD}
if [ -n "${3-}" ]; then
  to=$3
else
  full_ref=$(git rev-parse "$ref")
  to=${full_ref:0:7}
fi
repo=${GITHUB_REPOSITORY:-$(git remote get-url origin | sed -E 's#^(https://github\.com/|git@github\.com:)##; s#\.git$##')}

range=$ref
if [ -n "$prev_tag" ]; then range="$prev_tag..$ref"; fi
paths=()
if [ -n "${4-}" ]; then paths=(-- "$4"); fi

format=${RELEASE_NOTES_FORMAT:-friendly}
case "$format" in
  friendly|raw) ;;
  *) fail "Invalid format '$format'; expected 'friendly' or 'raw'" ;;
esac

sort_by_scope=${RELEASE_NOTES_SORT_BY_SCOPE:-false}
case "$sort_by_scope" in
  true|false) ;;
  *) fail "Invalid sort-by-scope '$sort_by_scope'; expected 'true' or 'false'" ;;
esac

us=$'\x1f'
rs=$'\x1e'
strip_pattern=${RELEASE_NOTES_STRIP_PATTERN-}
if [ -n "$strip_pattern" ]; then
  if [[ $strip_pattern == *$'\n'* ]]; then
    fail "Invalid strip-pattern: must be a single-line POSIX extended regular expression"
  fi
  if ! printf '' | sed -E "s${us}${strip_pattern}${us}${us}g" >/dev/null 2>&1; then
    fail "Invalid strip-pattern '$strip_pattern'"
  fi
fi

exclude_types=()
exclude_type_scopes=()
re_type_scope='^([a-z]+)\(([^)]+)\)$'
re_type='^[a-z]+$'
if [ -n "${RELEASE_NOTES_EXCLUDE-}" ]; then
  while IFS= read -r raw; do
    raw=${raw#"${raw%%[![:space:]]*}"}
    raw=${raw%"${raw##*[![:space:]]}"}
    [ -n "$raw" ] || continue
    if [[ $raw =~ $re_type_scope ]]; then
      exclude_type_scopes+=("${BASH_REMATCH[1]}(${BASH_REMATCH[2]})")
    elif [[ $raw =~ $re_type ]]; then
      exclude_types+=("$raw")
    else
      fail "Invalid exclude pattern '$raw'; expected 'type' or 'type(scope)'"
    fi
  done < <(printf '%s\n' "$RELEASE_NOTES_EXCLUDE" | tr ',' '\n')
fi

declare -A scope_label_map=()
re_scope_map='^([^:]+):[[:space:]]*(.+)$'
if [ -n "${RELEASE_NOTES_SCOPE_LABELS-}" ]; then
  while IFS= read -r raw; do
    raw=${raw%$'\r'}
    raw=${raw#"${raw%%[![:space:]]*}"}
    raw=${raw%"${raw##*[![:space:]]}"}
    [ -n "$raw" ] || continue
    [[ $raw == \#* ]] && continue
    if [[ $raw =~ $re_scope_map ]]; then
      skey=${BASH_REMATCH[1]}
      sval=${BASH_REMATCH[2]}
      skey=${skey%"${skey##*[![:space:]]}"}
      sval=${sval%"${sval##*[![:space:]]}"}
      if [ -z "$skey" ] || [ -z "$sval" ]; then
        fail "Invalid scope-labels line '$raw'; expected 'scope: Display Label'"
      fi
      scope_label_map["$skey"]="$sval"
    else
      fail "Invalid scope-labels line '$raw'; expected 'scope: Display Label'"
    fi
  done <<<"$RELEASE_NOTES_SCOPE_LABELS"
fi

declare -A collapse_map=()
if [ -n "${RELEASE_NOTES_COLLAPSE_SECTIONS-}" ]; then
  while IFS= read -r raw; do
    raw=${raw#"${raw%%[![:space:]]*}"}
    raw=${raw%"${raw##*[![:space:]]}"}
    [ -n "$raw" ] || continue
    case "$raw" in
      features|fixes|perf|ci|deps|others)
        collapse_map["$raw"]=1
        ;;
      breaking)
        fail "Invalid collapse-sections entry 'breaking'; breaking changes cannot be collapsed"
        ;;
      *)
        fail "Invalid collapse-sections entry '$raw'; expected one of features, fixes, perf, ci, deps, others"
        ;;
    esac
  done < <(printf '%s\n' "$RELEASE_NOTES_COLLAPSE_SECTIONS" | tr ',' '\n')
fi

# The merged PR that brought in a commit, or nothing.
pr_of() {
  if [ -z "${GH_TOKEN-}" ]; then return 0; fi
  gh api "repos/$repo/commits/$1/pulls" --jq 'map(select(.merged_at != null))[0].number // empty' 2>/dev/null || true
}

re_header='^([a-z]+)(\(([^)]*)\))?:'
is_excluded() {
  local subj=$1
  if [[ $subj =~ $re_header ]]; then
    local ctype=${BASH_REMATCH[1]}
    local cscope=${BASH_REMATCH[3]-}
    local pat
    if [ "${#exclude_types[@]}" -gt 0 ]; then
      for pat in "${exclude_types[@]}"; do
        if [ "$ctype" = "$pat" ]; then return 0; fi
      done
    fi
    if [ -n "$cscope" ] && [ "${#exclude_type_scopes[@]}" -gt 0 ]; then
      for pat in "${exclude_type_scopes[@]}"; do
        if [ "$ctype($cscope)" = "$pat" ]; then return 0; fi
      done
    fi
  fi
  return 1
}

re_std_cc='^([a-z]+)(\(([^)]*)\))?!?:[[:space:]]*(.+)$'
re_legacy_bang_cc='^([a-z]+)!(\(([^)]*)\)):[[:space:]]*(.+)$'
re_cap='^[a-z]([a-z]| |$)'
re_pr_suffix='^(.*) \(#([0-9]+)\)$'
re_breaking_line='^BREAKING[ -]CHANGE:[[:space:]]*(.+)$'
re_upgrade_line='^Upgrade:[[:space:]]*(.+)$'
re_note_line='^Release-Note:[[:space:]]*(.+)$'

bang='^[a-z]+(\([^)]*\))?!(\([^)]*\))?:'
re_feat='^feat(\([^)]*\))?:'
re_fix='^fix(\([^)]*\))?:'
re_perf='^perf(\([^)]*\))?:'
re_ci='^ci(\([^)]*\))?:'
re_deps='^(chore|build)\(deps\):'

breaking=() features=() fixes=() perf=() ci=() deps=() others=()
idx=0

# Listed first, so a bad range fails the script instead of giving empty notes.
commits=$(git rev-list --reverse "$range" "${paths[@]}")
for sha in $commits; do
  subject=$(git log -1 --format=%s "$sha")
  body=$(git log -1 --format=%b "$sha")

  # The version action's major rule, matched the way semantic-version does: the header pattern ("!" before the
  # colon; type!(scope): too, as older commits used it) against the start of the subject and of the body, and a
  # BREAKING CHANGE: footer against any body line.
  section_key=""
  if [[ $subject =~ $bang || $body =~ $bang ]] || grep -qE '^BREAKING[ -]CHANGE:' <<<"$body"; then
    section_key=breaking
  elif is_excluded "$subject"; then
    continue
  elif [[ $subject =~ $re_feat ]]; then
    section_key=features
  elif [[ $subject =~ $re_fix ]]; then
    section_key=fixes
  elif [[ $subject =~ $re_perf ]]; then
    section_key=perf
  elif [[ $subject =~ $re_ci ]]; then
    section_key=ci
  elif [[ $subject =~ $re_deps ]]; then
    section_key=deps
  else
    section_key=others
  fi

  if [[ $subject =~ $re_pr_suffix ]]; then
    clean_subject=${BASH_REMATCH[1]}
    pr=${BASH_REMATCH[2]}
  else
    clean_subject=$subject
    pr=$(pr_of "$sha")
  fi

  if [ -n "$strip_pattern" ]; then
    clean_subject=$(printf '%s' "$clean_subject" | sed -E "s${us}${strip_pattern}${us}${us}g; s/[[:space:]]{2,}/ /g; s/[[:space:]]+$//")
  fi

  display_scope=""
  if [ "$format" = "raw" ]; then
    if [[ $clean_subject =~ $re_legacy_bang_cc ]]; then
      display_scope=${BASH_REMATCH[3]-}
    elif [[ $clean_subject =~ $re_std_cc ]]; then
      display_scope=${BASH_REMATCH[3]-}
    fi
    if [ -n "$pr" ]; then
      entry="* $clean_subject #$pr"
    else
      entry="* $clean_subject ${sha:0:7}"
    fi
  else
    if [ -n "$pr" ]; then
      ref_str="(#$pr)"
    else
      ref_str="(${sha:0:7})"
    fi

    cscope=""
    desc=""
    matched_cc=false
    if [[ $clean_subject =~ $re_legacy_bang_cc ]]; then
      cscope=${BASH_REMATCH[3]-}
      desc=${BASH_REMATCH[4]}
      matched_cc=true
    elif [[ $clean_subject =~ $re_std_cc ]]; then
      cscope=${BASH_REMATCH[3]-}
      desc=${BASH_REMATCH[4]}
      matched_cc=true
    fi

    if [ "$matched_cc" = "true" ]; then
      if [[ $desc =~ $re_cap ]]; then
        first=${desc:0:1}
        desc="${first^^}${desc:1}"
      fi
      if [ -n "$cscope" ]; then
        if [ -n "${scope_label_map[$cscope]+x}" ]; then
          display_scope=${scope_label_map[$cscope]}
        elif [ "$section_key" = "deps" ] && [ "$cscope" = "deps" ]; then
          display_scope=""
        else
          display_scope=$cscope
        fi
      fi
      if [ -n "$display_scope" ]; then
        entry="* **${display_scope}:** ${desc} ${ref_str}"
      else
        entry="* ${desc} ${ref_str}"
      fi
    else
      entry="* ${clean_subject} ${ref_str}"
    fi
  fi

  encoded=$entry
  if [ -n "$body" ]; then
    while IFS= read -r line; do
      line=${line%$'\r'}
      if [[ $line =~ $re_breaking_line ]]; then
        encoded+="${rs}  > **Breaking:** ${BASH_REMATCH[1]}"
      elif [[ $line =~ $re_upgrade_line ]]; then
        encoded+="${rs}  > **Upgrade:** ${BASH_REMATCH[1]}"
      elif [[ $line =~ $re_note_line ]]; then
        encoded+="${rs}  > **Note:** ${BASH_REMATCH[1]}"
      fi
    done <<<"$body"
  fi

  idx=$((idx + 1))
  if [ -n "$display_scope" ]; then
    has_no_scope=0
  else
    has_no_scope=1
  fi
  row=$(printf '%d\t%s\t%06d\t%s' "$has_no_scope" "$display_scope" "$idx" "$encoded")

  case "$section_key" in
    breaking) breaking+=("$row") ;;
    features) features+=("$row") ;;
    fixes) fixes+=("$row") ;;
    perf) perf+=("$row") ;;
    ci) ci+=("$row") ;;
    deps) deps+=("$row") ;;
    others) others+=("$row") ;;
  esac
done

section() {
  local key=$1 title=$2
  shift 2
  if [ $# -eq 0 ]; then return 0; fi

  local rows=()
  if [ "$sort_by_scope" = "true" ]; then
    mapfile -t rows < <(printf '%s\n' "$@" | LC_ALL=C sort -t $'\t' -k1,1n -k2,2f -k3,3n)
  else
    rows=("$@")
  fi

  local collapsed=false
  if [ -n "${collapse_map[$key]+x}" ]; then
    collapsed=true
    printf '<details>\n<summary>%s (%d)</summary>\n\n' "$title" "${#rows[@]}"
  else
    printf '## %s\n\n' "$title"
  fi

  local row body_part
  for row in "${rows[@]}"; do
    body_part=${row#*$'\t'}
    body_part=${body_part#*$'\t'}
    body_part=${body_part#*$'\t'}
    printf '%s\n' "${body_part//$rs/$'\n'}"
  done

  if [ "$collapsed" = "true" ]; then
    printf '\n</details>\n\n'
  else
    printf '\n'
  fi
}

section breaking "💥 Breaking changes" "${breaking[@]}"
section features "🚀 Features" "${features[@]}"
section fixes "🐛 Bug fixes" "${fixes[@]}"
section perf "⚡ Performance" "${perf[@]}"
section ci "👷 CI" "${ci[@]}"
section deps "⬆️ Dependencies" "${deps[@]}"
section others "📦 Other changes" "${others[@]}"

if [ -n "$prev_tag" ]; then
  printf '**Full Changelog**: https://github.com/%s/compare/%s...%s\n' "$repo" "$prev_tag" "$to"
else
  printf '**Full Changelog**: https://github.com/%s/commits/%s\n' "$repo" "$to"
fi
