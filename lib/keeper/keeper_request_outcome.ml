type answer =
  { text : string
  ; turn_outcome : Keeper_turn_outcome.t
  ; turn_ref : Ids.Turn_ref.t
  ; delivered_to : Keeper_surface_post.delivery_target option
  ; reply_capture : Keeper_reply_capture.t option
  }

type t =
  | Turn_answered of answer
  | Turn_failed of
      { failure_class : Tool_result.tool_failure_class
      ; failure : Keeper_request_failure.t
      ; turn_ref : Ids.Turn_ref.t option
      }

let answered ?(text = "") ?delivered_to ?reply_capture ~turn_ref turn_outcome =
  Turn_answered { text; turn_outcome; turn_ref; delivered_to; reply_capture }
;;

let failed ?(failure_class = Tool_result.Runtime_failure) ?turn_ref cause =
  Turn_failed { failure_class; failure = { Keeper_request_failure.cause }; turn_ref }
;;

let of_core_error ?turn_ref error =
  let { Keeper_request_failure.cause } = Keeper_request_failure.of_core_error error in
  failed ?turn_ref cause
;;

let unknown_keeper ~keeper_name detail =
  failed ~failure_class:Tool_result.Workflow_rejection
    (Keeper_request_failure.Keeper_meta_unresolved { keeper = keeper_name; detail })
;;

let unpersisted ~turn_ref stage detail =
  failed ~turn_ref (Keeper_request_failure.Turn_continuation_unpersisted { stage; detail })
;;

let handed_over ~keeper_name ~turn_ref (left : Keeper_direct_gate_continuation.left_to_next_turn) =
  (match left with
   | Conversation_elsewhere why ->
     Log.Keeper.info ~keeper_name "request left to the Keeper's next turn: %s" why
   | Could_not_go_on why ->
     Log.Keeper.warn ~keeper_name
       "request could not go on and is left to the Keeper's next turn: %s" why);
  answered ~turn_ref Keeper_turn_outcome.Handed_to_next_turn
;;
