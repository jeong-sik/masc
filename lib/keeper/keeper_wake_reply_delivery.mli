(** Where the final text of a turn the scheduler runs goes (#57328).

    Such a turn did not start from a channel message, so no connector adapter
    carries its final text: it stays in the operator view. The text closes the
    turn's input message, the place a connector turn's [[Reply delivery]]
    takes, and names the channel the waking work came from when the wake
    carries one. *)

(** The [[Reply delivery]] block for a turn woken with [origin_channel], the
    routable channel of the work that woke it, or [None] when the wake carries
    none. A Slack origin adds the [context.wake_slack_drawing] section after
    it, which leaves out where final text goes. *)
val render : origin_channel:Keeper_continuation_channel.t option -> string
