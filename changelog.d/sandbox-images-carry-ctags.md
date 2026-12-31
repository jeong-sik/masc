### Added

- The `base` and `ocaml` sandbox images carry Universal Ctags, so a Keeper can
  list the definitions in a file without building the project. Images built
  earlier do not change: build again with `masc sandbox-image`, or with
  `masc sandbox-image --recipe ocaml --source <checkout>` for `ocaml`, and
  promote the new tag.
