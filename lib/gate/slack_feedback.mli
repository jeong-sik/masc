(** Slack_feedback — the feedback buttons under a Keeper's Slack answer.

    Each button's [value] names the Keeper, the turn and the rating, so a
    click read back from Slack says what it rates without a lookup (RFC
    a-slack-app-is-one-keepers-agent §3.5). A click is counted, not stored:
    only operator metrics read it.

    @see <https://docs.slack.dev/reference/block-kit/block-elements/feedback-buttons-element>
    feedback_buttons element *)

type rating =
  | Good
  | Bad

val rating_label : rating -> string
(** ["good"] or ["bad"]. *)

type t =
  { keeper_name : string
  ; turn : Ids.Turn_ref.t
  ; rating : rating
  }

val action_id : string
(** The buttons' [action_id], which a click carries back. *)

val buttons_block : keeper_name:string -> turn:Ids.Turn_ref.t -> Yojson.Safe.t option
(** A [context_actions] block holding the two buttons. [None] when a
    button's [value] would pass Slack's 2,000 characters: Slack would refuse
    the whole message for it. *)

val of_value : string -> (t, string) result
(** Read a clicked button's [value]. A value this module did not write is an
    [Error] naming what is wrong. *)
