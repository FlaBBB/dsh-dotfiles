# Skills

`install.sh` copies every directory here into `$DSH_HOME/skills/`, and skips a
name that already exists there — an installed skill is never overwritten, so
local edits survive a re-install. The shipped profile patch does not reference
these; `dsh-skill-filesystem` discovers them from the directory.

## Not vendored here

`impeccable` (2.3 MB, 63 files) is a third-party skill with its own licence, so
it is not committed to this repository. Install it into `$DSH_HOME/skills/` from
its upstream, or vendor a copy here if you prefer a self-contained clone.
