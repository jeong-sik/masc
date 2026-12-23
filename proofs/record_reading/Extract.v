(** The add-on workers' reading calls these. The search over earlier sessions,
    [start_of], is only for the proofs: the worker opens one session at a time
    and asks [look_back] about each. Disabling Extraction Optimize keeps every
    constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRecordReading Require Import RecordReadingLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "record_reading_laws.ml"
  next_read
  look_back.
