#!/bin/bash
# Exercise generated completions without consulting shell startup files.
set -euo pipefail
cli="${MCCLEAN_TEST_CLI:-target/release/mcclean}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"$cli" completions bash >"$work/mcclean.bash"
"$cli" completions zsh >"$work/_mcclean"
"$cli" completions fish >"$work/mcclean.fish"
bash -n "$work/mcclean.bash"
zsh -fn "$work/_mcclean"
if command -v fish >/dev/null; then
    fish --no-config --no-execute "$work/mcclean.fish"
fi
grep -q 'clean.*-l interactive' "$work/mcclean.fish"
grep -q -- '--dry-run' "$work/_mcclean"
source "$work/mcclean.bash"
COMP_WORDS=(mcclean sm)
COMP_CWORD=1
_mcclean
[[ " ${COMPREPLY[*]} " == *" smart "* ]]
COMP_WORDS=(mcclean clean --int)
COMP_CWORD=2
_mcclean
[[ " ${COMPREPLY[*]} " == *" --interactive "* ]]
echo 'Shell completion checks passed'
