(** Patchbay selects channel requests after admission. Writers who need a
    patch must have a matching path. Everyone else keeps their ordinary route
    when a readable scan establishes that no cable selects their standing. *)

type refusal =
  | Writer_refused of Slack_turn_admission_laws.reason
  | No_connector_path of string
      (** The Keeper's guest path is shut ({!Patchbay_runtime.connector_path_shut}).
          The text is for the operator's log: what to turn on, or the patch and
          why. *)
  | Continuation_unread of string
      (** Whether the turn goes on after a wait could not be read. *)

val open_turn :
  config:Workspace.config ->
  keeper_name:string ->
  chat_writer:Keeper_chat_writer.t ->
  route:Keeper_continuation_channel.t ->
  pending_continuation:
    (unit -> (Keeper_direct_gate_continuation.pending option, string) result) ->
  Keeper_chat_operation.t list ->
  (unit, refusal) result
(** Whether the turn of this batch may open. [chat_writer] is the one read of
    who wrote it, and it is every member's: a batch is one conversation of
    one writer. A request using its ordinary route reads no continuation.

    Each member's message adds one line to the cable's passage record when its
    turn opens. A turn that goes on after a wait is asked for its path again
    and adds none. One that a restart put back in the queue while it ran opens
    again, and its messages add their lines again. *)

val no_connector_path_notice : string
(** What the guest is told when there is [No_connector_path]: fixed text that says
    nothing of the patches. *)

val release_draft :
  ground:(unit -> (Patchbay_walk_host.ground, string) result) ->
  config:Workspace.config ->
  keeper_name:string ->
  chat_writer:Keeper_chat_writer.t ->
  operation_id:string ->
  message:string ->
  route:Keeper_continuation_channel.t ->
  tell:(string -> unit) ->
  (draft:string -> (unit, string) result) option
(** Hold a Discord draft before the first channel-visible effect. The
    adapter owns the draft and revalidates its binding after the review. *)

val release_answer :
  ground:(unit -> (Patchbay_walk_host.ground, string) result) ->
  config:Workspace.config ->
  keeper_name:string ->
  chat_writer:Keeper_chat_writer.t ->
  operation_id:string ->
  message:string ->
  route:Keeper_continuation_channel.t ->
  tell:(string -> unit) ->
  (Keeper_chat_slack.outgoing_reply -> (unit, string) result) option
(** Hold a selected Slack answer and its media until release. A refused
    answer never reaches the channel. A fixed notice may be sent only to a
    writer whose admission is still current. *)

val answer_not_sent_notice : string
(** What the guest is told of an answer that is held: fixed text that says
    neither why nor what. *)
