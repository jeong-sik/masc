(** Shared production-path assertions used by real vendor protocol fixtures. *)
type t
val create : ?redaction:Masc.Keeper_secret_redaction.t -> unit -> t
val start_runtime_attempt : t -> runtime_id:string -> attempt_index:int -> unit
val on_event : t -> Agent_core.Types.sse_event -> unit
val on_client_event : t -> Masc.Keeper_client_event.t -> unit
(** Feeds a native tool's progress and end; other events are not its own. *)
val snapshots : t -> Masc.Keeper_chat_event_log.journaled_event list * Yojson.Safe.t list
val events : t -> Masc.Keeper_chat_events.keeper_chat_event list
val check : t -> expected:Runtime_native_tools.completion list -> unit
val check_progress : t -> expected:(string * int option * string option) list ->
  expected_text:string -> running:bool -> unit
