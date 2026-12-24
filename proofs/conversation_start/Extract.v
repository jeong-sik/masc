(** [lib/keeper/keeper_session_record.ml] calls these. [first_lines] begins a
    record. [start_of] and [shown] say which rows of a store may be shown,
    [known_of] and [late_writers] say whose names a rule judges by. One Keeper's
    life is only for the proofs.
    Disabling Extraction Optimize keeps every constructor named in each
    match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascConversationStart Require Import ConversationStartLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "conversation_start_laws.ml"
  whole
  first_lines
  start_of
  shown
  known_of
  kept_by_a_clear
  late_writers.
