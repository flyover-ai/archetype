# Rulings

A ruling records a decision. It is numbered, it is short, and it is not a
diary. The number in the file name is the number in the title, four digits,
and it is not reused. `0000-template.md` is the form. Later rulings start at
`0001`.

The decision itself is the Decision section. It has four blocks, in this order:

- Card: which card or question identifier was put.
- Asked: what was asked, paraphrased enough that a reader who never saw the
  card can follow it. A quotation of the question belongs here if one is kept.
- Picked: the words that were chosen, as a blockquote, and only here when they
  are quoted.
- Meaning: what that choice means.

Quotes of Gregory belong in the Decision section and nowhere else. The Effect
section says where the decision lands, in a paraphrase. It names files and
behavior. It does not narrate the discussion that led there.

`scripts/check.sh` rejects a ruling file that is missing a section, uses the
wrong number, quotes outside the Decision section, or contains a machine-local
path such as a home directory, a temporary directory, or a drive letter.
