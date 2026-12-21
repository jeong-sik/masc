(** The way in for a Slack guest's message (RFC
    a-slack-guest-turn-passes-through-patchbay-jacks §3.3): when a guest's
    turn opens, the host follows the Keeper's guest message cable
    ({!Patchbay_runtime.follow_guest_message}). Without one the turn does not
    run. No other writer's turn is asked about a patch. *)

(** Why a guest's turn does not open. *)
type refusal =
  | No_guest_path of string
      (** No enabled patch carries the Keeper's guest messages, or the one that
          does is not open now. The text is for the operator's log: what to
          turn on, or the patch and why. *)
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
