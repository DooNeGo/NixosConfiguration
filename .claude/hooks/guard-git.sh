#!/usr/bin/env bash
# PreToolUse(Bash): ask before git commands that change `main` or cannot be taken back, in any spelling
# (`git -C dir push`, `git branch -df`, `a && git merge x`). A permission prefix rule matches one spelling only.
# Always asked: push, clean, reset --hard, checkout/restore of ".", force delete of a branch, tag -f. Asked only
# for main: merge, rebase and any reset while main is checked out, a merge inside a compound command, a rebase
# whose last operand is main, and branch -f/-d/-m, switch -C, checkout -B, update-ref that name main. Denied: `+refspec`
# and --mirror pushes (the -f/--force spellings are denied by settings.json). Other branches are the agent's to rewrite.
# A false positive costs one question; the force-push deny rule in settings.json still wins over this ask.
# Exit 1 does not block: without jq the prefix ask rules in settings.json stay as the fallback (blocking would stop every Bash call).
input=$(cat)
cmd=$(jq -r '.tool_input.command // empty' <<< "$input") || {
  echo "guard-git.sh: cannot read the hook input with jq, only the prefix ask rules apply" >&2
  exit 1
}
cwd=$(jq -r '.cwd // empty' <<< "$input")
cwd=${cwd:-$PWD}

is_main() { [ "$1" = main ] || [ "$1" = refs/heads/main ]; }

# One plain git command with quoted or escaped arguments: a separator inside an argument cannot start a second command.
is_literal_git_command() {
  local plain=$'[^;&|()\'"\\\\`$\n]'
  local escaped=$'\\\\[^\n]'
  local single_quoted="'[^']*'"
  local double_quoted='"([^"\\`$]|\\.)*"'
  local word="($plain|$escaped|$single_quoted|$double_quoted)"
  [[ $1 != *$'\n'* && $1 =~ ^[[:blank:]]*git[[:blank:]]+$word+$ ]]
}

reason=""
deny=""
while IFS= read -r segment; do
  read -ra t <<< "$segment"
  i=0
  while [ "$i" -lt "${#t[@]}" ] && [ "${t[$i]##*/}" != git ]; do i=$((i + 1)); done
  [ "$i" -lt "${#t[@]}" ] || continue
  i=$((i + 1))
  dir=$cwd
  # skip git's global options; -C, -c and the long path options take a separate argument
  while [ "$i" -lt "${#t[@]}" ]; do
    case "${t[$i]}" in
      -C)
        argument=${t[$((i + 1))]:-}
        case "$argument" in
          /*) dir=$argument ;;
          ?*) dir="$dir/$argument" ;;
        esac
        i=$((i + 2))
        ;;
      -c | --git-dir | --work-tree | --namespace) i=$((i + 2)) ;;
      -*) i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  sub="${t[$i]:-}"
  rest=("${t[@]:$((i + 1))}")
  flags=" ${rest[*]} "
  letters=""
  pos=()
  for a in "${rest[@]}"; do
    [ "$a" = -- ] && break
    case "$a" in
      --*) ;;
      -[a-zA-Z]*) letters+="${a#-}" ;;
      *) pos+=("$a") ;;
    esac
  done
  on_main() { [ "$(git -C "${dir:-.}" branch --show-current 2> /dev/null)" = main ]; }
  case "$sub" in
    push)
      for a in "${rest[@]}"; do
        case "$a" in
          +* | --mirror) deny="git push $a rewrites the remote" ;;
        esac
      done
      reason="git push"
      ;;
    clean) reason="git clean" ;;
    merge)
      if on_main; then
        reason="git merge on main"
      elif [ "$segment" != "$cmd" ] && ! is_literal_git_command "$cmd"; then
        # `git switch main && git merge x` merges on main although the branch is not main yet.
        reason="git merge inside a compound command"
      fi
      ;;
    rebase)
      if on_main; then
        reason="git rebase on main"
      else
        # `git rebase <upstream> main` rewrites main: the last operand is the branch being rebased.
        operands=()
        skip_value=false
        parse_options=true
        for a in "${rest[@]}"; do
          if "$skip_value"; then
            skip_value=false
            continue
          fi
          if "$parse_options"; then
            case "$a" in
              --) parse_options=false; continue ;;
              --onto | --exec | -x | --strategy | -s | --strategy-option | -X | --empty)
                skip_value=true
                continue
                ;;
              -*) continue ;;
            esac
          fi
          operands+=("$a")
        done
        if [ "${#operands[@]}" -ge 2 ]; then
          target=${operands[-1]//[\"\']/}
          is_main "$target" && reason="git rebase on main"
        fi
      fi
      ;;
    reset)
      if [[ "$flags" == *" --hard "* ]]; then
        reason="git reset --hard (discards work)"
      elif on_main; then
        reason="git reset on main"
      fi
      ;;
    branch)
      if [[ "$letters" == *D* ]] || { [[ "$letters" == *d* || "$flags" == *" --delete "* ]] && [[ "$letters" == *f* || "$flags" == *" --force "* ]]; }; then
        reason="git branch force delete"
      elif [[ "$letters" == *[dMm]* || "$flags" == *" --delete "* || "$flags" == *" --move "* ]]; then
        for p in "${pos[@]}"; do is_main "$p" && reason="git branch move or delete involving main"; done
      elif [[ "$letters" == *f* || "$flags" == *" --force "* ]]; then
        is_main "${pos[0]:-}" && reason="git branch -f main"
      fi
      ;;
    tag) [[ "$letters" == *f* || "$flags" == *" --force "* ]] && reason="git tag -f (moves a tag)" ;;
    update-ref) is_main "${pos[0]:-}" && reason="git update-ref main" ;;
    switch) [[ "$letters" == *C* || "$flags" == *" --force-create "* ]] && is_main "${pos[0]:-}" && reason="git switch -C main" ;;
    checkout)
      if [[ "$flags" == *" . "* ]]; then
        reason="git checkout . (discards worktree changes)"
      elif [[ "$letters" == *B* ]] && is_main "${pos[0]:-}"; then
        reason="git checkout -B main"
      fi
      ;;
    restore)
      if [[ "$flags" == *" . "* || "$flags" == *" :/ "* ]]; then
        if [[ "$flags" != *" --staged "* && "$letters" != *S* ]] || [[ "$flags" == *" --worktree "* || "$letters" == *W* ]]; then
          reason="git restore . (discards worktree changes)"
        fi
      fi
      ;;
  esac
  [ -z "$reason$deny" ] || break
done < <(printf '%s\n' "$cmd" | sed -E 's/(&&|\|\||;|\||\()/\n/g')
if [ -n "$deny" ]; then
  jq -n --arg r "$deny: force pushes are prohibited" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
  exit 0
fi
[ -n "$reason" ] || exit 0
jq -n --arg r "$reason: the owner confirms it" \
  '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "ask", permissionDecisionReason: $r}}'
