# Working in this repository

Read [CONTRIBUTING.md](CONTRIBUTING.md) before changing anything. It is the
contributor guide. This file is only the entry point.

The standing bar is the one recorded in zetesis ruling 0010:
<https://github.com/GregoryGelfond/zetesis/blob/main/docs/rulings/0010-standing-bar.md>.
In short, the repository is mission-critical. A diagnostic names the fault and
where it happened. Each rule and each pinned version is stated once. Library
behavior comes before a command-line wrapper. The only lint escape is a narrow
`expect` with a reason, or a named ruff ignore with a reason. A test name
states one proposition. Do not weaken a gate to make a change fit.

`scripts/check.sh` is the gate. Hosted CI runs that script; it does not define
another one.
