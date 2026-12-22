(** Where the final text of a turn the scheduler runs goes (#57328).

    Such a turn did not start from a channel message, so no connector adapter
    carries its final text: it stays in the operator view. The text closes the
    turn's input message, the place a connector turn's [[Reply delivery]]
    takes, and names the channel the waking work came from when the wake
    carries one. *)

(** The routable channel of the work that woke the turn. *)
type origin =
  | Takes_posts of Keeper_continuation_channel.t
  | Takes_no_posts of Keeper_continuation_channel.t
      (** The conversation of a Slack writer whom the Keeper's own posts do not
          reach ({!Keeper_chat_writer.takes_posts}), such as a guest. *)

val origin : keeper_name:string -> Keeper_continuation_channel.t -> origin
(** Read now whether the channel takes posts. What it says is for the text
    alone: [keeper_surface_post] reads it again when it is called. *)

(** The [[Reply delivery]] block for a turn woken with [origin_channel], or
    [None] when the wake carries no routable channel. The block says how to
    post back to the channel only where that posts. A Slack origin that takes
    posts adds the [context.wake_slack_drawing] section after it, which leaves
    out where final text goes. *)
val render : origin_channel:origin option -> string
