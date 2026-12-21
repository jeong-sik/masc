(** Slack_ask_choice — the controls that answer a [masc_ask] question in Slack.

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
(** The first reserved [action_id] in model-authored blocks, including a
    menu or submit button, wherever it is nested. *)

val blocks :
  ask_id:string -> body:string -> multiple:bool -> labels:string list ->
  Yojson.Safe.t list option
(** A single recorded question. [None] if any label would have to change
    or the controls cannot represent the full question. *)

type press = private {
  ask_id : string;
  body : string;
  team_id : string;
  channel_id : string;
  message_ts : string;
  thread_ts : string option;
  bot_user_id : string;
  user_id : string;
  user_team_id : string;
  selection : Connector_choice.selection list;
  control : Connector_laws.control;
  multiple : bool;
}

val decode : Yojson.Safe.t -> press option
(** A single [block_actions] submission. Changing a multi-select or
    deselecting a single option commits nothing. Pressing submit with an
    empty selection decodes so {!matches} can refuse it with a private notice. *)

val matches : press -> multiple:bool -> labels:string list -> bool
