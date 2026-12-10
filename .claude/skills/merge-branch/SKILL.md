---
name: merge-branch
description: Merges a finished branch into main - review check, squash to logical commits, fast-forward or merge commit, branch deletion. Use when the owner tells to merge a branch into main or to prepare it for merge ("сливай", "готовь ветку к слиянию").
argument-hint: "[branch] [--rebase-next BRANCH]"
---

# Merge a branch into main

A request to only prepare the branch stops after step 5: the merge waits for its own command.

Arguments: $ARGUMENTS (default: the current branch)

Done when the branch is merged into `main` (fast-forward for one commit, a merge commit for more), deleted, and nothing else was rebased, pushed or touched. Preparing only is done when the commits are squashed, step 5 passes and nothing is merged.

1. Unrelated changes (lock files, other agents' files) are reported and left out of every commit. The branch's own uncommitted work is committed in logical groups first (the merge command is the ask to commit); the review of step 3 covers the working tree when the branch has no commits.
2. Harness pass, before the review (during the task the harness is not touched unless the owner asks): `grep -rn` the old wording of what the branch changed (a renamed term, option or file, a replaced behaviour) in docs, rules, skills, `CLAUDE.md`, `--help` and comments, and fix what went stale; update the memory files that name the branch or its state. Show the harness diff to the owner together with the review.
3. A `/code-review` of this branch must already have run in this conversation with its findings reported and fixed or accepted. If not, run it with the scope named in its arguments (only the branch's own changes: `git diff main...<branch>` and its uncommitted work), report its findings and stop: the owner merges only after seeing the review.
   The review covers the tip it ran on: note `git rev-parse HEAD` when it ends, and when the branch has a later commit (a fix after the review, a squash that changes the tree) it has not been reviewed, so say so in the report instead of calling the branch ready.
4. Squash to the logical commits: the feature with its tests, unrelated host changes, documentation (the owner prefers these few over one commit per concern): `git reset --soft $(git merge-base main HEAD)` and `git reset` (no `git add -N` first: it registers deletions in the wrong group), then stage each group with `git add -A -- <paths>` and commit it with an English message. Check `git diff --cached --stat` before each commit; when a file belongs to two groups, put the whole file into the later one; when that leaves the first commit unbuildable, stage only its hunk: `git diff -U0 -- <file> | <keep the hunk> | git apply --cached --unidiff-zero`. After the last commit, build the first commit alone (`git checkout HEAD~N`) and return. `git rebase -i` does not work here.
   Run `scripts/lint.sh` without a pipe before the first commit and continue only when its exit code is 0 (join the commands with `&&`).
5. Before merging, `git fetch origin` and `git rev-list --left-right --count main...origin/main`. Behind only: have the owner run `git pull --ff-only origin main` from `main`. Both sides have unique commits: stop and ask how to reconcile. Current or ahead only: continue.
6. `git switch main`, note `main_tip=$(git rev-parse main)` and `reviewed_tip=$(git rev-parse <branch>)`, then count `git rev-list --count main..<branch>`: one commit -> `git merge --ff-only $reviewed_tip`; two or more -> `git merge --no-ff $reviewed_tip -m "Merge branch '<branch>'"` (add the attribution lines as further `-m` paragraphs; `git merge -F -` does not read stdin). Merging the tip hash, not the branch name, merges what was reviewed even if the branch moves. The guard hook asks the owner to confirm. When `main` has moved since `main_tip`, or the branch moved since the review, stop and ask the owner before rebasing or reviewing again.
7. Verify that `main` (fast-forward) or its second parent (merge commit) equals `reviewed_tip`; if not, report the discrepancy and stop. Then `git branch -d <branch>` without asking: a merged branch is not kept.
8. Rebase another branch only when `--rebase-next` or the owner names it; push never, unless asked.

Report the resulting `git log --oneline` of `main` and the branches left.
