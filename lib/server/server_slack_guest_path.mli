(** The way in for a Slack guest's message and the way out for the answer (RFC
    a-slack-guest-turn-passes-through-patchbay-jacks §3.3, §3.5): when a
    guest's turn opens, the host follows the Keeper's guest message cable
    ({!Patchbay_runtime.follow_guest_message}), and when it has an answer, the
    guest answer cable ({!Patchbay_runtime.follow_guest_answer}). Without the
    first the turn does not run, and without the second its answer is not
    sent. No other writer's turn is asked about a patch. *)

(** Why a guest's turn does not open. *)
type refusal =
  | No_guest_path of string
      (** The Keeper's guest path is shut ({!Patchbay_runtime.guest_path_shut}).
          The text is for the operator's log: what to turn on, or the patch and
          why. *)
  | Continuation_unread of string
      (** Whether the turn goes on after a wait could not be read. *)

val open_turn :
  config:Workspace.config ->
  keeper_name:string ->
  chat_writer:Keeper_turn_principal.chat_writer ->
  pending_continuation:
    (unit -> (Keeper_direct_gate_continuation.pending option, string) result) ->
  Keeper_chat_operation.t list ->
  (unit, refusal) result
(** Whether the turn of this batch may open. [chat_writer] is the one read of
    who wrote it, and it is every member's: a batch is one conversation of
    one writer. For any writer but a [Guest] the answer is [Ok ()], and
    neither the patches nor [pending_continuation] is read.

    Each member's message adds one line to the cable's passage record when its
    turn opens. A turn that goes on after a wait is asked for its path again
    and adds none. One that a restart put back in the queue while it ran opens
    again, and its messages add their lines again. *)

val no_guest_path_notice : string
(** What the guest is told when there is [No_guest_path]: fixed text that says
    nothing of the patches. *)

val release_answer :
  ground:(unit -> (Patchbay_walk_host.ground, string) result) ->
  config:Workspace.config ->
  keeper_name:string ->
  chat_writer:Keeper_turn_principal.chat_writer ->
  operation_id:string ->
  guest_message:string ->
  route:Keeper_continuation_channel.t ->
  tell:(string -> unit) ->
  (Keeper_chat_slack.outgoing_reply -> (unit, string) result) option
(** The [release_reply] of {!Keeper_chat_slack.adapter_loop} for a turn: what
    lets a guest's reply go, and keeps everything else of the turn from the
    guest. [None] for any other writer, whose reply no patch is asked about.

    [chat_writer] is the one read the turn opened with, and [guest_message] is
    what the guest wrote in the turn's messages. Whether the guest at [route]
    is still let in is read again right before the reply goes.

    [Error] tells the operator's log why the reply is held, and nothing of
    what it said. {!answer_not_sent_notice} then goes to [tell], unless the
    guest is no longer let in. *)

val answer_not_sent_notice : string
(** What the guest is told of an answer that is held: fixed text that says
    neither why nor what. *)
