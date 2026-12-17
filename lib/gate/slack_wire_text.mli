(** Slack user-mention escapes in message text: [<@U…>] and [<@U…|label>].
    An id starts with [U] or [W]. Channel ([<#…>]), special ([<!…>]) and
    link ([<http…>]) escapes are plain text here.

    Wire format:
    https://api.slack.com/reference/surfaces/formatting#mentioning-users *)

type piece =
  | Text of string
  | User_mention of
      { user_id : string
      ; label : string option
          (** The label Slack wrote after [|], untrimmed; [None] for [<@U…>]. *)
      ; raw : string  (** The escape exactly as written. *)
      }

val pieces : string -> piece list
(** The text cut into plain runs and user mentions, in order. Concatenating
    each [Text] and each mention's [raw] gives back the input. *)

val user_ids : string -> string list
(** The user ids the text mentions, in first-mention order, each once. *)
