(** The month's allowance of a Mistral Vibe plan, read from an open ACP
    session without a model call.

    Vibe 3.1.0 gives each failure it knows a JSON-RPC code of its own and
    answers the rest with an internal error. A plan that covers no more calls
    is one of the rest: the provider's HTTP 402 is only in the error's text.
    The same session answers {!account_read_method} with the allowance in
    numbers. *)

type t =
  { used_percent : float  (** 100 is the whole allowance. *)
  ; resets_at : float option  (** Unix seconds. *)
  ; pay_as_you_go : bool  (** Calls past the allowance are billed, not refused. *)
  }

val account_read_method : string
(** Vibe's own ACP method. Its one parameter is the [sessionId]. *)

val read_timeout_s : float
(** The bound on one read. Vibe asks its provider over HTTP for the answer. *)

val of_account : Yojson.Safe.t -> (t option, string) result
(** Decode the answer. [Ok None]: the account was read and states no allowance,
    as for a key that may not read it, or when billing did not answer Vibe in
    time. [Error]: Vibe could not read the account, or a field does not have
    the form Vibe 3.1.0 sends.

    [paygEnabled] is [false] also when billing did not tell Vibe. *)

val spent : t -> bool
(** The plan refuses calls until it resets. *)

val leaves_the_cause_open : int -> bool
(** Whether a failure with this JSON-RPC code can be a spent plan: an internal
    error, or a compaction whose own model call failed. Vibe's other numbers
    name the cause, such as a rate limit or a full context. *)
