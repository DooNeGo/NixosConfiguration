---
paths:
  - "**/*.nix"
  - "**/*.sh"
  - "**/*.zsh"
  - "_[a-z]*"
---

# Comments

- Write a comment only for a constraint or a reason that the code does not show, in one or two lines.
- Leave out instructions for running something by hand (they go to `docs/` or the reply), restatements of the code or an identifier, and text that `docs/` already holds, history (what an old version did, plan steps) and commented-out code.
- Before committing, read the comment lines of the diff and drop those that fail this test.
