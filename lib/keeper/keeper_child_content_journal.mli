(** The {!Keeper_receiver_journal} of received child content, one store for
    each invocation, independent of the root chat's bus and client lifetime.

    An observation's key is the actual observation ID, the original ordinal and
    the channel, and a replay has to agree in the full scoped payload. Unknown
    and later snapshots have distinct accepted IDs: append the same redacted
    publication again after [Commit_unconfirmed], and never remint a frame
    observation or prepare it again with another source, redactor or attempt.
    Each block commits separately, so a receipt is not full-envelope
    completeness. Source and attempt are captured execution facts, not inferred
    task ownership. *)

type receiver =
  { receiver_generation : string
  ; session_id : string
  ; client_uuid : string
  }

include
  Keeper_receiver_journal.S
  with type observation := Keeper_child_content.view
   and type receiver := receiver

type t

val create :
  base_path:string ->
  keeper_name:string ->
  source:Keeper_native_task_journal.source ->
  redact_text:(string -> string) ->
  t

val prepare :
  t ->
  attempt:Runtime_native_tasks.attempt ->
  Keeper_claude_task_binding.child_observation ->
  (publication, Keeper_receiver_journal.error) result

val observe :
  t ->
  attempt:Runtime_native_tasks.attempt ->
  Keeper_claude_task_binding.child_observation ->
  commit Keeper_receiver_journal.outcome
(** {!prepare} and [publish]. A failure is kept in {!health}. *)

type issue =
  { observation_id : string
  ; ordinal : int
  ; channel : Runtime_claude_stream_event.content_channel
  ; error : Keeper_receiver_journal.error option
  ; cleanup_failure : Keeper_receiver_journal.cleanup_failure list
  }

val health : t -> issue list
(** Collector-local failures only; after the collector is gone, historical
    coverage is unknown. An empty list or a valid read is not evidence of
    completeness or liveness. *)
