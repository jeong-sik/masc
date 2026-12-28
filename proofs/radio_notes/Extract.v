From Stdlib Require Import ExtrOcamlBasic.
From MascRadioNotes Require Import RadioNotesLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_notes_laws.ml" state_of include_artist may_quote.
