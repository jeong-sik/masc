(** The standing the server gives a runtime or an account
    ([lib/runtime/runtime_standing.mli], RFC
    quotas-says-who-works-what-is-usable-and-when-limits-free D4).

    One proven function on the server decides it. The TUI decodes it and
    draws it, and decides no standing of its own. *)

type state = Runtime_standing_laws.state =
  | Blocked_account
      (** The account itself was refused. With [Cause_window] its allowance ran
          out: it is called again, and last until [until]. With any other cause a
          call is refused until a person helps. *)
  | Deferred
      (** It is told to rest until [until]. It is not called before a time its
          provider set. A time MASC set only puts it after the others. *)
  | Blocked  (** Its last call failed. It is called after the others. *)
  | Verified  (** The last call on it answered. *)
  | Unverified  (** No call on it has answered since the server started. *)

(** Why a runtime or an account is blocked or deferred. *)
type cause = Runtime_standing_laws.cause =
  | Cause_rate  (** a per-minute or concurrency limit (a 429) *)
  | Cause_window  (** a spent usage window *)
  | Cause_payment
  | Cause_credential
  | Cause_provider  (** a provider-side error *)
  | Cause_connection
  | Cause_request  (** the provider refused the request *)
  | Cause_key_missing
  | Cause_program_missing
      (** the program of its client is not on the computer the server runs on *)

(** Who set the time a deferral ends. *)
type until_by = Runtime_standing_laws.until_by =
  | By_provider  (** the provider's stated reset or Retry-After *)
  | By_masc  (** MASC's own wait after a 429 that stated none *)

type t = {
  state : state;
  cause : cause option;
  until : (float * until_by) option;
      (** When the last rest that holds it ends, and who set that time. *)
}

val read :
  string ->
  state:string ->
  cause:string option ->
  until:(float * string) option ->
  (t, string) result
(** [read path ~state ~cause ~until] is the standing these words of
    {!Runtime_standing_vocabulary} spell. The error of a word that names
    nothing says its field below [path], as in [path.until.by]. *)

val holds_calls_back : t -> bool
(** [true] for [Blocked_account], [Deferred] and [Blocked]. A held-back
    runtime is still called when its lane has no other candidate (D2), so
    this is not whether it can be called. *)
