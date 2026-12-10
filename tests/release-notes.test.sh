#!/usr/bin/env bash
# Runs release-notes.sh against a throwaway repository and compares its notes with the expected Markdown.
set -euo pipefail

script="$(cd "$(dirname "$0")/.." && pwd)/release-notes/release-notes.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cd "$work"
git init -q -b main
git config user.name test
git config user.email test@example.com
git config commit.gpgsign false
git config tag.gpgsign false

commit() { git commit -q --allow-empty -m "$1" ${2:+-m "$2"}; }

commit "feat: first release"
first_sha=$(git rev-parse HEAD)
git tag v1.0.0
commit "feat(ui): add a dark theme (#12)"
commit "fix: handle empty input (#13)"
commit "perf(cache): halve startup memory usage (#130)"
commit "ci(cd): cache the Go build (#14)"
commit "chore(deps): update module foo to v2 (#15)"
commit "docs: explain the config"
docs_sha=$(git rev-parse HEAD)
commit "feat(api)!: drop the v1 endpoints (#16)"
commit "refactor: split the parser (#17)" "BREAKING CHANGE: the parser package moved"
commit "test: cover the parser"
test_sha=$(git rev-parse HEAD)
commit "feat: describe the rules (#18)" "Mentions type!: and BREAKING CHANGE: inline, which isn't a footer."
commit "fix!(legacy): old bang placement (#19)"
commit "chore: rename the config (#20)" "BREAKING-CHANGE: config.yml is now settings.yml"
commit "feat(parser): add support (nested parens): foo (#21)"
commit "fix(parser): handle error (nested parens): bar (#22)"
commit "ci(workflow): matrix support (nested parens): baz (#23)"

export GITHUB_REPOSITORY=owner/repo
unset GH_TOKEN

check() {
  local name=$1 expected=$2
  shift 2
  local actual
  actual=$("$script" "$@")
  if [ "$actual" != "$expected" ]; then
    echo "FAIL: $name"
    diff -u <(echo "$expected") <(echo "$actual") || true
    exit 1
  fi
  echo "ok: $name"
}

check "groups commits since the last release in friendly format by default" "$(
  cat <<EOF
## 💥 Breaking changes

* **api:** Drop the v1 endpoints (#16)
* Split the parser (#17)
  > **Breaking:** the parser package moved
* **legacy:** Old bang placement (#19)
* Rename the config (#20)
  > **Breaking:** config.yml is now settings.yml

## 🚀 Features

* **ui:** Add a dark theme (#12)
* Describe the rules (#18)
* **parser:** Add support (nested parens): foo (#21)

## 🐛 Bug fixes

* Handle empty input (#13)
* **parser:** Handle error (nested parens): bar (#22)

## ⚡ Performance

* **cache:** Halve startup memory usage (#130)

## 👷 CI

* **cd:** Cache the Go build (#14)
* **workflow:** Matrix support (nested parens): baz (#23)

## ⬆️ Dependencies

* Update module foo to v2 (#15)

## 📦 Other changes

* Explain the config (${docs_sha:0:7})
* Cover the parser (${test_sha:0:7})

**Full Changelog**: https://github.com/owner/repo/compare/v1.0.0...v2.0.0
EOF
)" v1.0.0 HEAD v2.0.0

RELEASE_NOTES_FORMAT=raw check "raw format preserves literal Conventional Commit subjects" "$(
  cat <<EOF
## 💥 Breaking changes

* feat(api)!: drop the v1 endpoints #16
* refactor: split the parser #17
  > **Breaking:** the parser package moved
* fix!(legacy): old bang placement #19
* chore: rename the config #20
  > **Breaking:** config.yml is now settings.yml

## 🚀 Features

* feat(ui): add a dark theme #12
* feat: describe the rules #18
* feat(parser): add support (nested parens): foo #21

## 🐛 Bug fixes

* fix: handle empty input #13
* fix(parser): handle error (nested parens): bar #22

## ⚡ Performance

* perf(cache): halve startup memory usage #130

## 👷 CI

* ci(cd): cache the Go build #14
* ci(workflow): matrix support (nested parens): baz #23

## ⬆️ Dependencies

* chore(deps): update module foo to v2 #15

## 📦 Other changes

* docs: explain the config ${docs_sha:0:7}
* test: cover the parser ${test_sha:0:7}

**Full Changelog**: https://github.com/owner/repo/compare/v1.0.0...v2.0.0
EOF
)" v1.0.0 HEAD v2.0.0

check "first release lists every commit and leaves out empty sections" "$(
  cat <<EOF
## 🚀 Features

* First release (${first_sha:0:7})

**Full Changelog**: https://github.com/owner/repo/commits/v1.0.0
EOF
)" "" v1.0.0 v1.0.0

check "defaults to short sha when tag is omitted" "$(
  cat <<EOF
## 🚀 Features

* First release (${first_sha:0:7})

**Full Changelog**: https://github.com/owner/repo/commits/${first_sha:0:7}
EOF
)" "" v1.0.0

# A repository releasing several things: only the commits under the given path, and every commit without one.
git tag v2.0.0
mkdir -p images/a images/b
echo a >images/a/Dockerfile
git add images/a && git commit -q -m "feat(a): add image a (#30)"
echo b >images/b/Dockerfile
git add images/b && git commit -q -m "feat(b): add image b (#31)"
echo a2 >>images/a/Dockerfile
git add images/a && git commit -q -m "fix(a): pin the base (#32)"

check "only the commits under the change path" "$(
  cat <<EOF
## 🚀 Features

* **a:** Add image a (#30)

## 🐛 Bug fixes

* **a:** Pin the base (#32)

**Full Changelog**: https://github.com/owner/repo/compare/v2.0.0...a-1.0.0
EOF
)" v2.0.0 HEAD a-1.0.0 images/a

check "every commit without a change path" "$(
  cat <<EOF
## 🚀 Features

* **a:** Add image a (#30)
* **b:** Add image b (#31)

## 🐛 Bug fixes

* **a:** Pin the base (#32)

**Full Changelog**: https://github.com/owner/repo/compare/v2.0.0...v2.1.0
EOF
)" v2.0.0 HEAD v2.1.0 ""

if "$script" no-such-tag HEAD >/dev/null 2>&1; then
  echo "FAIL: a bad range must fail"
  exit 1
fi
echo "ok: a bad range fails"

# Excluding housekeeping commits by type or type(scope); breaking changes are never excluded.
git tag v2.1.0
commit "feat(web): add keyboard shortcut (#40)"
commit "fix(deps): handle lockfile error (#41)"
commit "ci(cd): speed up cache restore (#42)"
commit "chore(deps): bump foo to v3 (#43)"
commit "docs(context): refresh pointer index (#44)"
commit "docs: add migration guide (#45)"
commit "test: stabilize flaky spec (#46)"
commit "chore(deps)!: drop runtime v1 (#47)"
commit "test: rewrite harness (#48)" "BREAKING CHANGE: harness format changed"

RELEASE_NOTES_EXCLUDE="test, ci" check "excludes types and drops empty sections while keeping breaking changes" "$(
  cat <<EOF
## 💥 Breaking changes

* **deps:** Drop runtime v1 (#47)
* Rewrite harness (#48)
  > **Breaking:** harness format changed

## 🚀 Features

* **web:** Add keyboard shortcut (#40)

## 🐛 Bug fixes

* **deps:** Handle lockfile error (#41)

## ⬆️ Dependencies

* Bump foo to v3 (#43)

## 📦 Other changes

* **context:** Refresh pointer index (#44)
* Add migration guide (#45)

**Full Changelog**: https://github.com/owner/repo/compare/v2.1.0...v3.0.0
EOF
)" v2.1.0 HEAD v3.0.0

RELEASE_NOTES_EXCLUDE=$'  docs(context) \n\n  chore(deps)  \n  test\n  ci' \
  check "excludes multiline type(scope) without matching other types sharing that scope" "$(
  cat <<EOF
## 💥 Breaking changes

* **deps:** Drop runtime v1 (#47)
* Rewrite harness (#48)
  > **Breaking:** harness format changed

## 🚀 Features

* **web:** Add keyboard shortcut (#40)

## 🐛 Bug fixes

* **deps:** Handle lockfile error (#41)

## 📦 Other changes

* Add migration guide (#45)

**Full Changelog**: https://github.com/owner/repo/compare/v2.1.0...v3.0.0
EOF
)" v2.1.0 HEAD v3.0.0

for bad in "INVALID" "feat()" "(scope)" "feat(a)(b)"; do
  if RELEASE_NOTES_EXCLUDE="$bad" "$script" v2.1.0 HEAD v3.0.0 >/dev/null 2>&1; then
    echo "FAIL: invalid exclude pattern '$bad' must fail"
    exit 1
  fi
  echo "ok: invalid exclude pattern '$bad' fails"
done

# Smart capitalization, strip-pattern, scope-labels, sort-by-scope, Upgrade/Release-Note trailers, collapse-sections.
git tag v3.0.0
commit "feat(web): open details from Seerr (MRU-92) (#50)"
commit "feat(ha): allow PostgreSQL RollingUpdate (MRU-83, MRU-84) (#51)" $'Upgrade: Set LEADER_ELECTION_ENABLED=true on PostgreSQL.\nRelease-Note: SQLite stays single-pod.'
commit "feat(web): qBittorrent sync for v2/api (#52)"
commit "feat: \`cd.yml\` gate on release environment (#53)"
commit "feat(auth): keep OIDC sign-ins working (MRU-82) (#54)"
commit "build(deps): update gradle to v9 (#55)"
commit "docs: add FAQ (#56)"

RELEASE_NOTES_STRIP_PATTERN=' \([A-Z]+-[0-9]+(, [A-Z]+-[0-9]+)*\)' \
  RELEASE_NOTES_SCOPE_LABELS=$'# Miru display labels\nweb: Web UI\nha: High Availability\nauth: Auth & OIDC\n' \
  RELEASE_NOTES_SORT_BY_SCOPE=true \
  RELEASE_NOTES_COLLAPSE_SECTIONS="deps, others" \
  check "friendly format with strip-pattern, scope-labels, sort-by-scope, trailers, and collapse-sections" "$(
  cat <<EOF
## 🚀 Features

* **Auth & OIDC:** Keep OIDC sign-ins working (#54)
* **High Availability:** Allow PostgreSQL RollingUpdate (#51)
  > **Upgrade:** Set LEADER_ELECTION_ENABLED=true on PostgreSQL.
  > **Note:** SQLite stays single-pod.
* **Web UI:** Open details from Seerr (#50)
* **Web UI:** qBittorrent sync for v2/api (#52)
* \`cd.yml\` gate on release environment (#53)

<details>
<summary>⬆️ Dependencies (1)</summary>

* Update gradle to v9 (#55)

</details>

<details>
<summary>📦 Other changes (1)</summary>

* Add FAQ (#56)

</details>

**Full Changelog**: https://github.com/owner/repo/compare/v3.0.0...v3.1.0
EOF
)" v3.0.0 HEAD v3.1.0

# Validation error checks for new inputs.
if RELEASE_NOTES_FORMAT=bogus "$script" v3.0.0 HEAD v3.1.0 >/dev/null 2>&1; then
  echo "FAIL: invalid format must fail"; exit 1
fi
echo "ok: invalid format fails"

if RELEASE_NOTES_SORT_BY_SCOPE=yes "$script" v3.0.0 HEAD v3.1.0 >/dev/null 2>&1; then
  echo "FAIL: invalid sort-by-scope must fail"; exit 1
fi
echo "ok: invalid sort-by-scope fails"

if RELEASE_NOTES_STRIP_PATTERN='[unterminated' "$script" v3.0.0 HEAD v3.1.0 >/dev/null 2>&1; then
  echo "FAIL: invalid strip-pattern must fail"; exit 1
fi
echo "ok: invalid strip-pattern fails"

if RELEASE_NOTES_SCOPE_LABELS='missing-colon' "$script" v3.0.0 HEAD v3.1.0 >/dev/null 2>&1; then
  echo "FAIL: malformed scope-labels must fail"; exit 1
fi
echo "ok: malformed scope-labels fails"

for bad_sec in "breaking" "unknown"; do
  if RELEASE_NOTES_COLLAPSE_SECTIONS="$bad_sec" "$script" v3.0.0 HEAD v3.1.0 >/dev/null 2>&1; then
    echo "FAIL: invalid collapse-sections '$bad_sec' must fail"; exit 1
  fi
  echo "ok: invalid collapse-sections '$bad_sec' fails"
done

# SHA-256 repository: 64-character commit hashes work end to end.
sha256_repo="$work/sha256"
git init -q -b main --object-format=sha256 "$sha256_repo"
(
  cd "$sha256_repo"
  git config user.name test
  git config user.email test@example.com
  git config commit.gpgsign false
  git config tag.gpgsign false
  commit "feat: initial sha256 commit"
  sha256_sha=$(git rev-parse HEAD)
  [ "${#sha256_sha}" -eq 64 ] || { echo "FAIL: expected 64-char sha256 hash"; exit 1; }
  check "works in a SHA-256 repository" "$(
    cat <<EOF
## 🚀 Features

* Initial sha256 commit (${sha256_sha:0:7})

**Full Changelog**: https://github.com/owner/repo/commits/v1.0.0
EOF
  )" "" HEAD v1.0.0
)
