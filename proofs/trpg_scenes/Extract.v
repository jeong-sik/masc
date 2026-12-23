(** The TRPG table calls these. Choices, seats, proposals and rounds are few,
    so [nat] extracts to OCaml [int]. Disabling Extraction Optimize keeps
    every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascTrpgScenes Require Import TrpgSceneLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "trpg_scene_laws.ml"
  flaw_of
  can_be_told
  opens
  latest_for
  next_proposal
  design_read
  note_flaw
  opens_from
  waits_for_a_design
  no_pictures
  ask_picture
  picture_came.
