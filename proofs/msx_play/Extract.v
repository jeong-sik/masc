(** The MSX machine calls this for a press of keys, a change of disks and the
    word to the board. A number of frames becomes an OCaml [int]. Disabling
    Extraction Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascMsxPlay Require Import MsxPlayLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ] "(fun z s n -> if n <= 0 then z () else s (n - 1))".

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "msx_play_laws.ml"
  press change announced.
