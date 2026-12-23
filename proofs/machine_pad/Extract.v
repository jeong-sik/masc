(** The host calls [check], the play page's seat [screen_for], and the DOS
    worker the rest. Names are OCaml [string]s. The calls and their histories
    stay out of the extracted module. Disabling Extraction Optimize keeps every
    constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascMachinePad Require Import MachinePadLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "machine_pad_laws.ml"
  holds
  held_by_another
  gone
  recipient_refusal
  check
  recheck
  after_call
  screen_for.
