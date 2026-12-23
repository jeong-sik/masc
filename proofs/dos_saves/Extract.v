(** The machine asks [would_lose] before a load, [restore_would_lose] and
    [restore_objection] around a restore, [after_run] after each run, and
    [at_start] when its worker starts. [leave] and [before_restore] come before
    the machine is replaced or ejected. The files and the history of calls stay
    out of the extracted module. Disabling Extraction Optimize keeps every
    constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascDosSaves Require Import DosSaveLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "dos_save_laws.ml"
  callers_own
  would_lose
  restore_would_lose
  restore_objection
  first_notes
  leave
  before_restore
  after_run
  at_start.
