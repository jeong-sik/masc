(** The machines call this for a restore, a delete, a save and a page of the
    list. A number of saves becomes an OCaml [int]. Disabling Extraction
    Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascMachineSaves Require Import MachineSavesLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ] "(fun z s n -> if n <= 0 then z () else s (n - 1))".

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "machine_saves_laws.ml"
  restore_call delete_call save_call room_for callers_own counting page.
