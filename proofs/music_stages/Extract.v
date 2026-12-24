(** When a note begins, the sound thread asks [volume_lengths] and [lengths_of]
    once for how long its volume and its tone take for each stage. [cut_blocks] is
    how long a note fades that another of its class cuts. The numbers fit into 31
    bits below [most_rate], so [N] and [Z] become [int]. The proofs stay out of the
    extracted module. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlZInt.
From MascMusicStages Require Import MusicStagesLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "music_stages_laws.ml"
  most_rate
  block
  lengths_of
  volume_lengths
  cut_blocks.
