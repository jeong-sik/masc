type binding =
  | Unbound
  | Bound of Keeper_model_input_demotion.completed_arguments option

type t =
  { keeper_name : string
  ; whole_when_unbound : string
  ; seed : Agent_core.Types.message list
  ; completed_before : int
  ; replay_prefix : Keeper_replay_prefix.projection
  ; mutable binding : binding
  }

let create ~keeper_name ~whole_when_unbound ~seed ~completed_before ~replay_prefix =
  { keeper_name; whole_when_unbound; seed; completed_before; replay_prefix; binding = Unbound }
;;

let binding_error_to_string = function
  | Keeper_model_input_demotion.Invalid_argument_seed error ->
    Keeper_transcript_unit.show_structural_error error
  | Argument_seed_prefix_mismatch Keeper_replay_prefix.Prefix_longer_than_messages ->
    "completed argument seed is longer than the canonical request"
  | Argument_seed_prefix_mismatch Keeper_replay_prefix.Prefix_message_mismatch ->
    "completed argument seed differs from the canonical request"
  | Argument_replay_prefix_mismatch error -> Keeper_replay_prefix.restore_error_to_string error
  | Argument_occurrence_mismatch ->
    "completed ToolUse sequence differs from the dispatch request"
;;

let bind
      { keeper_name; whole_when_unbound; seed; completed_before; replay_prefix; binding = _ }
      messages
  =
  match
    Keeper_message_measurement.offload_model_input_cpu (fun () ->
      Keeper_model_input_demotion.bind_completed_arguments
        ~completed_before
        ~seed
        ~replay_prefix
        messages)
  with
  | Ok arguments -> Some arguments
  | Error error ->
    Log.Keeper.warn
      ~keeper_name
      "model input kept original %s: %s"
      whole_when_unbound
      (binding_error_to_string error);
    None
;;

(* Agent Core can decode a retained checkpoint again after dispatch, so the set
   is bound to the first request made and not to the seed's own values. *)
let for_request t messages =
  match t.binding with
  | Bound arguments -> arguments
  | Unbound ->
    let arguments = bind t messages in
    t.binding <- Bound arguments;
    arguments
;;

let narrow_to t arguments = t.binding <- Bound arguments
