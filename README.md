# archetype

archetype is the starter kit for Flyover AI repositories. A repository
created from it is gated from birth: one local check, the same check in CI,
and a template that can carry later fixes into every child.

The form is a [Copier](https://copier.readthedocs.io) template, pinned at
9.19.1. `copier update` pulls later fixes into a child, so this repository
stays the source of the gate instead of a one-time copy.

Create a repository with:

```sh
uvx copier@9.19.1 copy gh:flyover-ai/archetype <dir>
```

Answer the questions: project name, slug, description, language (`rust` or
`python`), and GitHub owner (default `flyover-ai`). The license is MIT OR
Apache-2.0 and the author is Gregory Gelfond. The template body lives in
`template/`, so this repository's own tooling is not copied into the child.

From the child, later:

```sh
uvx copier@9.19.1 update
```

Keep `.copier-answers.yml` committed. `scripts/check.sh` is the gate in the
child and in this repository. Hosted CI runs that script. It is corroboration,
not a second gate.

As of 4 December 2026, crapper and dryer are not in the gate. Both score Rust
and Python, crapper for a CRAP score below 10 and dryer for duplication below
0.8, and neither publishes a checksummed release this repository can pin.
