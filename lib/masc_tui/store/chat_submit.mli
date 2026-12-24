(** Sends a message to a Keeper: to whom, and whether it steers the running turn or waits. *)

open Masc_tui_core
open Masc_tui_protocol

val btw_max_scroll : Model.t -> int

type queue_run_next = {
  keeper : string;
  request_id : string;
  body : string;
  interrupt_token : string option;
}

val queue_run_next_target : Model.t -> queue_run_next option
(** The visible first queued request owned by this TUI session, with the
    exact currently observed turn that its action can interrupt. *)

type steer_refusal =
  | Steer_turn_not_cuttable
      (** No request this TUI submitted is streaming for the Keeper, and the
          Owner's turn row shows a chat operation (a request someone else
          sent: another Keeper's delegated request, a connector message) or a
          maintenance run. *)
  | Steer_no_turn_row
      (** No request this TUI submitted is streaming for the Keeper, and the
          Owner's turn row is idle, unavailable or not read yet, so there is
          no running turn to name. *)
  | Steer_no_control_token
      (** The Keeper's chat control token has not reached this TUI yet. *)

type steer_resolution =
  | Steer_own of { control_token : string; operation_id : string }
      (** [operation_id] is this TUI's own streaming request. *)
  | Steer_autonomous_turn of { control_token : string; interrupt_token : string }
      (** [interrupt_token] is the token the Owner published with its running
          autonomous turn ({!Fleet_turns.owner_turn_for}). The Owner cuts that
          turn and gives the next slot to the chat queue. *)
  | Steer_refused of steer_refusal

val resolve_steer : keeper:string -> Model.t -> steer_resolution
(** What a steer submission may cut on [keeper]: the request this TUI submitted
    and still streams, otherwise the Keeper's running autonomous turn. A
    request another client sent is never a target. *)

val build_chat_submit_cmd :
  Model.t ->
  Drafts.pending_message ->
  mode:Wire_chat_submit.submit_mode ->
  is_btw:bool ->
  Cmd.t

val start_btw_query :
  now:Clock.Mono.t -> prompt:string -> Model.t -> Model.t * Cmd.t list

val queue_intro_rows : Model.t -> keeper:string -> int
(** Rows of the queue intro for [keeper]: the Keeper's work overview plus two
    when it has rows, and the attention count plus three when it is positive.
    *)
