module Codec = Keeper_official_client_context_codec
module Objects = Agent_core.Checkpoint_objects
module Projection = Keeper_official_client_context_projection

type t =
  { message_count : int
  ; sha256 : string
  }

(* A turn sends its carried context again with every resume. A bridged turn is
   one the vendor session answered itself, or one a resume is handed
   ([Keeper_turn_bridge.prepend_resume_handoff]). Neither makes the session's
   history another one. *)
let changes_the_history message =
  (not (Projection.is_carried_on_resume message))
  && Option.is_none (Keeper_turn_bridge.bridged_turn_ref_of_message message)
;;

(* [Canonical_source] text, which holds no tool result's age: the same
   message gives the same step whenever the turn starts. *)
let step chain message =
  Codec.encode Codec.Canonical_source message
  |> Objects.digest_of_bytes
  |> Objects.chain_step chain
;;

let of_turn
      ~history_front
      ~(system_guard : Projection.canonical_system_guard)
      ~initial_messages
      ~nudges
  =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    let { Objects.base_messages = stored; base_chain }, after =
      Keeper_turn_history.stored_and_after history_front
      |> Option.value ~default:(Objects.whole, initial_messages)
    in
    let added = List.filter changes_the_history after @ nudges in
    let history = List.fold_left step base_chain added in
    let source =
      `Assoc
        (("system_prompt", `String system_guard.guard_system_prompt)
         :: ("history", `String (history :> string))
         :: system_guard.guard_rest)
    in
    { message_count = stored + List.length added
    ; sha256 =
        Llm_provider.Compact_json.to_string source
        |> Agent_core_sha256.digest_string
        |> Agent_core_sha256.to_hex
    })
;;
