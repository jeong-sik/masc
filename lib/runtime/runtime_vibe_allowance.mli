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
(** Decode the answer. [Ok None]: the account states no allowance, as for a
    key that may not read it. [Error] names the field whose form is not the
    one Vibe 3.1.0 sends. *)

val spent : t -> bool
(** The plan refuses calls until it resets. *)
