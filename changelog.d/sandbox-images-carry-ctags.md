### Added

- The `base` and `ocaml` sandbox images carry Universal Ctags, so a Keeper can
  list the definitions in a file without building the project. Images built
  earlier do not change: build again with `masc sandbox-image` and promote the
  new tag.
