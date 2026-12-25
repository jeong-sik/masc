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

val in_front : Model.t -> Answer_guard.front option
(** What one key would answer now: the question in an open question window, or
    the request that [Y] and [N] decide. [None] while an answer is on its way,
    so a request comes up again when sending fails, and for a goal, which [Y]
    only opens. *)

val picked : before:Model.t -> after:Model.t -> Answer_guard.front option
(** The question in the open question window, when the step from [before] to
    [after] chose, changed or cleared its answer. *)

val answered : Cmd.t list -> Answer_guard.request list
(** The requests that these commands answer. *)

val teleport_blocked : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val active_attention_query : Model.t -> string
(** The Work filter query while the Work inbox is in front with no overlay and
    no inspector; the empty string otherwise. *)

val dive_attention_entry : Model.t -> Attention.entry -> Model.t * Cmd.t list
