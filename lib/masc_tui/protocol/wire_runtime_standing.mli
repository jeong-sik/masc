(** The standing the server gives a runtime or an account
    ([lib/runtime/runtime_standing.mli], RFC
    quotas-says-who-works-what-is-usable-and-when-limits-free D4).

    One proven function on the server decides it. The TUI decodes it and
    draws it, and decides no standing of its own. *)

type state =
  | Blocked_account
      (** The provider refused every request on the account, so each of its
          runtimes is held back. *)
  | Deferred
      (** Other candidates are called first until [until]; with no other
          candidate the lane still calls it (D2). *)
  | Blocked  (** Calls fail until someone fixes the cause. *)
  | Verified  (** The last call on it answered. *)
  | Unverified  (** No call on it has answered since the server started. *)

(** Why a runtime or an account is blocked or deferred. *)
type cause =
  | Cause_rate  (** a per-minute or concurrency limit (a 429) *)
  | Cause_window  (** a spent usage window *)
  | Cause_payment
  | Cause_credential
  | Cause_provider  (** a provider-side error *)
  | Cause_connection
  | Cause_request  (** the provider refused the request *)
  | Cause_key_missing

(** Who set the time a deferral ends. *)
type until_by =
  | Until_by_provider  (** the provider's stated reset or Retry-After *)
  | Until_by_masc  (** MASC's own wait after a 429 that stated none *)

type t = {
  state : state;
  cause : cause option;
  until : (float * until_by) option;
      (** When the last rest that holds it ends, and who set that time. *)
}

val decode : Yojson.Safe.t -> (t, string) result
(** Decode the server's [standing] object. An unknown [state], [cause] or
    [until_by] is an error, and so is an [until] without an [until_by] or the
    other way round. *)

val holds_calls_back : t -> bool
(** [true] for [Blocked_account], [Deferred] and [Blocked]. A held-back
    runtime is still called when its lane has no other candidate (D2), so
    this is not whether it can be called. *)
