#!/usr/bin/env bash
set -euo pipefail

if [[ "$EVENT" == pull_request ]]; then
    # Checkout uses the PR merge commit. Its first parent is the tested base.
    base=HEAD^1
else
    base=$PUSH_BEFORE
    if [[ -n "$base" ]] && ! git cat-file -e "$base^{commit}" 2>/dev/null; then
        git fetch --no-tags --depth=1 origin "$base" || base=
    fi
fi

go=false
macos=false
changed="$RUNNER_TEMP/nestsaldo-ci-paths"
if [[ -n "$base" ]] && git diff --name-only --no-renames -z "$base" HEAD -- > "$changed"; then
    while IFS= read -r -d '' path; do
        case "$path" in
            macOS/*|bridge/tests/*|scripts/build/*|scripts/qa/*|scripts/tests/*) macos=true ;;
            docs/*|README.md|AGENTS.md|CHANGELOG.md|CONTRIBUTING.md|SECURITY.md|.github/CI.md|.github/PULL_REQUEST_TEMPLATE.md) ;;
            .github/ISSUE_TEMPLATE/*|LICENSE|.editorconfig|.gitignore) ;;
            *) go=true; macos=true ;;
        esac
    done < "$changed"
else
    # If the comparison is unavailable, run every check.
    go=true
    macos=true
fi

printf 'go=%s\nmacos=%s\n' "$go" "$macos" >> "$GITHUB_OUTPUT"
printf 'Linux Go: %s\nmacOS native: %s\n' "$go" "$macos"
