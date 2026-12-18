(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascChatOperationReducer Require Import ChatOperationReducerLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_chat_operation_reducer_laws.ml"
  all_failure_kinds
  is_terminal
  classify_batch_role
  effect_next_state
  effect_input_policy
  decide_command
  InputRelease.writable
  InputRelease.consume.
