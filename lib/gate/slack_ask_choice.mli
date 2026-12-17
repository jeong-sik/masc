(** Slack_ask_choice — the buttons that answer a [masc_ask] question in Slack.

    Only masc draws these buttons, from the recorded question. A click is
    trusted to name a choice of the question shown above it, so a Keeper must
    not be able to put one under words of its own (RFC
    a-keeper-asks-in-slack-and-a-button-answers §3 D2). The function that
    reads a click's [action_id] is the one that refuses Keeper-written blocks,
    so the two cannot come to disagree about what such a button is.

    @see <https://docs.slack.dev/reference/block-kit/blocks/actions-block>
    actions block *)

val max_choices : int
(** Elements Slack allows in one [actions] block. *)

val action_id : int -> string
(** The [action_id] of the button at this 1-based position. Slack wants each
    one unique within its block. *)

val position_of_action_id : string -> int option
(** The position an [action_id] names, when {!action_id} wrote it for a
    position in [1..max_choices]. Any other text is [None]. *)

val first_action_id : Yojson.Safe.t -> string option
(** The first [action_id] in this block, at any depth, that
    {!position_of_action_id} reads as a question button. *)
