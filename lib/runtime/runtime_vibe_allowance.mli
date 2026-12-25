(** Whether a failed Mistral Vibe prompt met a spent plan.

    From 3.2.0 on, Vibe says so in the error's data. Vibe 3.1 gives each
    failure it knows a JSON-RPC code of its own and answers the rest with an
    internal error. A plan that covers no more calls is one of the rest: the
    provider's HTTP 402 is only in the error's text. Then the open session
    states the month's allowance in numbers ({!account_read_method}), without a
    model call. *)

type named_cause =
  | Allowance_spent of { resets_at : float option }
      (** Vibe says that the plan, or a limit set on it, covers no more calls.
          It leaves the reset (Unix seconds) out when that is not the month's,
          and when its own lookup, bounded at two seconds, was too slow. *)
  | Not_named
      (** An internal error, or a compaction whose own model call failed: a
          spent plan is possible. *)
  | Another_cause  (** Such as a rate limit or a full context. *)

val named_cause : code:int -> data:Yojson.Safe.t option -> named_cause
(** What a prompt's JSON-RPC error says about its cause. *)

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
    the form that Vibe 3.1.0 to 3.2.9 send.

    [paygEnabled] is [false] also when billing did not tell Vibe. *)

val spent : t -> bool
(** The plan refuses calls until it resets. *)
