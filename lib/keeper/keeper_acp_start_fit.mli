(** Fitting the opening message of a fresh ACP session under the bytes its
    host keeps whole.

    A fresh session carries the history it continues in its opening message.
    agy keeps one message whole only through
    {!Runtime_acp_protocol.antigravity_message_max_bytes} and cuts a larger one
    without refusing it (#41906), so a message over that size is refused
    before it is sent. The history range a start would otherwise carry comes
    from the window rule, which knows nothing of that size. This module
    shortens the history until the message fits, oldest history first, and
    refuses only when the message is over the limit without the history a
    budget can drop. *)

type measure =
  { message_bytes : int  (** The text bytes of the opening message. *)
  ; history_bytes : int
        (** The measured bytes of the history range the message carries,
            under the measure the range's budget is counted in. *)
  }

type 'e within_error =
  | Budget_refused
      (** The range could not be cut to the budget: what no cut removes is
          already larger than it. *)
  | Compose_failed of 'e

type 'e failure =
  | Over of Runtime_acp_protocol.message_over_limit
      (** The smallest message composed is still over the limit. *)
  | Failed of 'e

val fit
  :  max_bytes:int
  -> compose_whole:(unit -> ('a * measure, 'e) result)
  -> compose_within:(history_budget:int -> ('a * measure, 'e within_error) result)
  -> ('a, 'e failure) result
(** [compose_whole] composes the message with the range the window rule
    chose. When it is over [max_bytes], [fit] searches budgets in an open
    integer bracket [(low, high)] starting at [(-1, max 1 history_bytes)]:
    it tries the linear step [n] bytes below the history carried when that
    falls inside [(low, high)], and bisects the bracket otherwise so framing
    overshoot or [Budget_refused] at small budgets still probes intermediate
    budgets. Each [Budget_refused] raises [low] and each over-limit message
    lowers [high], so the bracket strictly narrows until a message fits or
    [low + 1 >= high]. *)
