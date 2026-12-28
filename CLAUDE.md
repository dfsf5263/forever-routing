# Forever Routing

A standalone addon that gives any other addon the quickest safe way from one place to another. This repo is public.

- Test: `luacheck .` and `lua5.1 tests/run.lua`

## Rules

- `kit/` is plain Lua 5.1 with no game calls and no libraries. It must also run on Lua 5.4.
- The kit knows nothing about the addon using it: no quests, items, prices or bags.
- Every rule in the kit has a hand-worked test.
- `kit/World.lua`, `kit/Ground.lua` and `data/` are generated outside this repo. Never change them by hand.
- Data may be packed tightly, but its format is explained where it is. Code is never minified or obfuscated: Blizzard's and CurseForge's rules forbid hiding it.
- Ship only what the addon needs.
- Never commit Blizzard's artwork, a game file, or data copied from an addon whose license doesn't allow use under GPLv3. Credit what is used in `THIRD-PARTY.md`, and keep it here in a readable form.
- Never put a character name or account name in this repo.
- Docs and comments describe only the current state. Git is the history.
- Commit messages follow Conventional Commits. Ask before publishing a release.
