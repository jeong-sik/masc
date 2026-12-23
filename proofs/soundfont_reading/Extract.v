(** [read] takes the bytes of a file, one at a time, and gives a font or why there
    is none. When a channel takes a preset, [preset_for] finds it, [recordings]
    what it can play, and [numbered] gives each a number. [struck] picks from
    those for each key. The numbers fit into
    31 bits, so [N] and [Z] become [int]. The proofs stay out of the extracted
    module. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt ExtrOcamlZInt.
From MascSoundfontReading Require Import SoundfontReadingLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "soundfont_reading_laws.ml"
  read
  preset_for
  recordings
  numbered
  struck.
