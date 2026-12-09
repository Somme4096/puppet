# puppet

`puppet` is a Zig repository managed by `mise`, `hk`, and `strict`.

## Environment

`mise` installs `zig`, `zls`, `hk`, and `strict` from `mise.toml`.
`mise` runs `zig` to compile `puppet`, `prop`, and the policy linter from `build.zig`.

## Verification

On every commit, `hk` runs hooks from `hk.pkl`.
`hk` runs `zig` to check source files, policy rules, and `prop` tests, and `hk` runs `strict` on `README.md`.
`hk` validates commit messages against Conventional Commits and checks commit messages for disallowed punctuation.

```sh
zig build test
zig build lint
strict check --repo . --deny-warnings README.md
hk check --all
```
