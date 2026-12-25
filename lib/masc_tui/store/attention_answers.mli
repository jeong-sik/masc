(** Answers what waits for the operator: questions, approvals and confirmations. *)

open Masc_tui_core
open Masc_tui_protocol

val submit_ask_modal : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val submit_ask_choice :
  now:Clock.Mono.t ->
  Wire_approvals.ask_row ->
  choice_1based:int ->
  Model.t ->
  Model.t * Cmd.t list

val fast_approve_top : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val fast_deny_top : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val in_front : Model.t -> Answer_guard.in_front
(** What [Y], [N], [a] to [d] and the palette answer here, and the verification
    that [a] approves. A window or a menu does not change what is under it. *)

val answers :
  before:Model.t -> after:Model.t -> Cmd.t list -> Answer_guard.answer list
(** What a step answered: a choice taken in the open question window, and the
    requests that its commands decide. *)

val teleport_blocked : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val active_attention_query : Model.t -> string
(** The Work filter query while the Work inbox is in front with no overlay and
    no inspector; the empty string otherwise. *)

val dive_attention_entry : Model.t -> Attention.entry -> Model.t * Cmd.t list
