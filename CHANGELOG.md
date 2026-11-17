# Changelog

Each release is named for the month it ships in: `vYEAR.MONTH.N`, where N counts from 0 within
the month. So `v2026.11.0` is that month's first release, and `v2026.11.1` its second.

Each section says what someone using this setup would notice. The newest release is first.

## [2026.11.3] - 2026-11-17

- `claude-resume` lists your Claude Code sessions from every folder and resumes the one you pick
  in the folder it started in. `setup.sh` installs it at `~/.local/bin/claude-resume`. On Windows,
  where `setup.sh` doesn't run, run it from a checkout with `py bin\claude-resume`.
- CI's secret scan, and its skip for files a pull request already tested, run from the actions
  in `.github/actions/kit/`.

## [2026.11.2] - 2026-11-08

- Releases have versions. Each one is tagged, listed on the repo's Releases page with its notes,
  and described in this file.
