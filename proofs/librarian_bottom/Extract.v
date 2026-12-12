From Coq Require Import ExtrOcamlBasic.
From MascLibrarianBottom Require Import LibrarianBottomLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "librarian_bottom_laws.ml"
  judge silent learn known empty call_list find_fact select consistent decision e4.
