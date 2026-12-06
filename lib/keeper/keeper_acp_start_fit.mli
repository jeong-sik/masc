(** Fitting the opening message of a fresh ACP session under the bytes its
    host keeps whole.

    A fresh session carries the history it continues in its opening message.
    agy keeps one message whole only through
    {!Runtime_acp_client.antigravity_message_max_bytes} and cuts a larger one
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
  | Over of Runtime_acp_client.message_over_limit
      (** The smallest message composed is still over the limit. *)
  | Failed of 'e

val fit
  :  max_bytes:int
  -> compose_whole:(unit -> ('a * measure, 'e) result)
  -> compose_within:(history_budget:int -> ('a * measure, 'e within_error) result)
  -> ('a, 'e failure) result
(** [compose_whole] composes the message with the range the window rule
    chose. When it is over [max_bytes] by [n] bytes, [compose_within] composes
    it again with a history budget [n] bytes below the history it carried,
    and so on from each message composed. The budget falls with every step
    and stops at zero, so the walk ends. *)
