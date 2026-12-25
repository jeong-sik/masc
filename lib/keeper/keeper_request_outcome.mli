(** How the turn of a chat request ended, for whoever asked. *)

(** What a turn left for the person who asked. *)
type answer =
  { text : string
      (** The Keeper's own words, as the model wrote them. [""] when it said
          nothing. *)
  ; turn_outcome : Keeper_turn_outcome.t
  ; turn_ref : Ids.Turn_ref.t
  ; delivered_to : Keeper_surface_post.delivery_target option
      (** Where a tool already delivered a message. [Terminal_effect_settled]
          always has it. [Continuation_checkpoint] has it when the Keeper
          posted before it stopped, which does not finish the request. No
          other outcome has it. {!Keeper_turn_reply.of_run} pairs the two. *)
  ; reply_capture : Keeper_reply_capture.t option
      (** The record of the provider input that wrote [text]. *)
  }

type t =
  | Turn_answered of answer
  | Turn_failed of
      { failure_class : Tool_result.tool_failure_class
      ; failure : Keeper_request_failure.t
      ; turn_ref : Ids.Turn_ref.t option
          (** [None] when the request ended before it became a turn. *)
      }

val answered :
  ?text:string ->
  ?delivered_to:Keeper_surface_post.delivery_target ->
  ?reply_capture:Keeper_reply_capture.t ->
  turn_ref:Ids.Turn_ref.t ->
  Keeper_turn_outcome.t ->
  t

val failed :
  ?failure_class:Tool_result.tool_failure_class ->
  ?turn_ref:Ids.Turn_ref.t ->
  Keeper_request_failure.cause ->
  t
(** [failure_class] is [Runtime_failure] unless given. *)

val of_core_error : ?turn_ref:Ids.Turn_ref.t -> Agent_core.Error.t -> t

val unknown_keeper : keeper_name:string -> string -> t
(** The caller named a Keeper that is not there. The turn did not fail. *)

val unpersisted :
  turn_ref:Ids.Turn_ref.t -> Keeper_request_failure.continuation_stage -> string -> t
(** What the request goes on from could not be read or saved. *)

val handed_over :
  keeper_name:string ->
  turn_ref:Ids.Turn_ref.t ->
  Keeper_direct_gate_continuation.left_to_next_turn ->
  t
(** The request ends here and the Keeper's next turn answers it. The person does
    not have to act on that and is told nothing. The operator reads the reason
    in the log: a warning when something could not be read or saved. *)
