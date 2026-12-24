(** Which Slack threads a Keeper has joined by receiving a turn there (RFC
    a-keeper-has-its-own-slack-app §3.5, the second way to join).

    The Keeper's attention log is the authority: a [triggered] Slack row whose
    registration, channel and thread root match. This table is derived from it and only
    saves reading the log again. The first question about a Keeper reads its
    whole log; afterwards every triggered row the gateway writes is added
    here. The
    key includes the workspace base path, so two workspaces in one process
    never share an answer. *)

(** How the gateway first admitted a recorded Slack message. *)
type admission_route =
  | Triggered_route
  | Ambient_route

val admission_route : Keeper_external_attention.item -> (admission_route, string) result
(** Read from the row's single [route] metadata entry. Any other shape is an
    [Error]. *)

type thread = {
  registration : string option;
  channel_id : string;
  root_ts : string;  (** The thread's first message: [thread_ts], or the message's own [ts] when it starts the thread. *)
}

val admission_key : string
val admission_fields :
  (string * string) list ->
  (((string * Yojson.Safe.t) list * string option) option, string) result
(** Decode the single private admission record. The registration is absent
    on legacy rows and in the test operator environment. Never use an
    unregistered row to establish a registered app's thread. *)

val joined : base_dir:string -> keeper_name:string -> thread -> (bool, string) result
(** [Error] when the Keeper's attention log cannot be read in full. Nothing is
    cached then, so the next question reads it again. *)

val remember_turn : base_dir:string -> keeper_name:string -> thread -> unit
(** Record that a [triggered] row for [thread] is now in the Keeper's
    attention log, whatever became of the turn. Call it after the row is
    written. *)
