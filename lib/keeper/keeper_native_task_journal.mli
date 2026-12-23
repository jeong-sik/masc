(** The {!Keeper_receiver_journal} of privately admitted native task
    observations, one store for each receiver session. An observation's key is
    its event UUID.

    A read that finds no terminal row is not proof that the task completed. *)

type source =
  | Operation of Keeper_chat_operation.Operation_id.t
  | Autonomous_turn of Ids.Turn_ref.t

val observed_source : source -> Runtime_native_tasks.source
(** The source as an observation's origin names it. *)

type receiver =
  { receiver_generation : string
  ; session_id : string
  }

include
  Keeper_receiver_journal.S
  with type observation := Runtime_native_tasks.t
   and type receiver := receiver
(** [discover] and [discover_hints] also answer the receivers of known process
    issues, even when a failed first append left no file. *)

type t

val create :
  base_path:string ->
  keeper_name:string ->
  source:source ->
  redact_text:(string -> string) ->
  t

val prepare :
  t ->
  attempt:Runtime_native_tasks.attempt ->
  Keeper_claude_task_binding.bound ->
  (publication, Keeper_receiver_journal.error) result

val observe :
  t ->
  attempt:Runtime_native_tasks.attempt ->
  Keeper_claude_task_binding.bound ->
  commit Keeper_receiver_journal.outcome
(** {!prepare} and [publish]. A failure is kept in {!health} and in the
    process's issues. *)

type issue =
  { event_uuid : string
  ; error : Keeper_receiver_journal.error option
  ; cleanup_failure : Keeper_receiver_journal.cleanup_failure list
  }

val health : t -> issue list

type process_issue =
  { receiver : receiver option
  ; issue : issue
  }

type issue_snapshot =
  { process_epoch : string
  ; issues : process_issue list
  }

val issue_snapshot :
  base_path:string ->
  keeper_name:string ->
  (issue_snapshot, Keeper_receiver_journal.error) result
(** Known failure and cleanup snapshots from this server process only. No
    collector or DB handles are retained; successful observations are not
    registered and do not clear prior failures. Historical coverage remains
    unknown. A [None] receiver means that the publication could not be prepared. *)
