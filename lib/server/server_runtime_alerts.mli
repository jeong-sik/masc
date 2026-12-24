(** What the operator is told only a person can clear.

    The list is read from process state each time it is asked for and is not
    stored. It names facts and the account scope or assignment they are about;
    it carries no provider text.

    A turn whose every candidate failed, the spare ones included, raises no
    alert of its own. A network failure, a rate limit or a timeout passes. An
    account refused with a 403 that gives no reason and a model the provider no
    longer has (404) do not, and a Keeper's turn that meets them leaves nothing
    here. *)

(** Why a configured account needs a person. *)
type account_cause =
  | Credential_rejected
      (** the provider refused the credential: a 401, or an official client
          whose login ended *)
  | Payment_refused
      (** the provider refused to serve the account until it is paid for (a 402,
          or an official client that says so) and stated no time it will serve
          it again *)
  | Every_request_refused
      (** the smallest request was refused too: a spend-limit 400 lands here,
          a single malformed request does not *)
  | Key_unreadable
      (** there is no key for the account: the settings declare none, or the one
          they declare cannot be read *)
  | Home_unusable
      (** MASC cannot use the [config.toml] of the account's Codex home *)

type alert =
  | Account_needs_person of
      { scope_id : string
      ; accounts : string list
            (** The account by the name a person gave it, sorted: more than one
                when several share its key or its login. *)
      ; runtime_ids : string list  (** The runtimes that use the account, sorted. *)
      ; cause : account_cause
      }
      (** One per account scope, however many runtimes share it. *)
  | No_callable_candidate of
      { assignment_id : string
      ; release_at : float  (** Unix seconds: the earliest stated release *)
      ; release_runtime_id : string  (** the candidate that releases then *)
      ; keepers : string list  (** the running operator Keepers on it, sorted *)
      }
      (** Every candidate an operator Keeper's walk on this
          assignment holds, spare candidates included, rests until a time its
          provider stated, so the walk calls nothing. *)
  | Verifier_lane_blocked of
      { lane_id : string
      ; slot_ids : string list
            (** declared or admitted slots, sorted; empty when no account of the
                lane's steps does its work *)
      ; release_at : float option
            (** Unix seconds: the earliest stated release when one is known *)
      ; release_runtime_id : string option
      }
      (** The [verifier_exact] completion-review lane is on and has no slot, or
          every slot on it is rejected at admission, resting/exhausted, or
          holding an unreadable/refused account, or the most recent review walk
          exhausted every attempted slot without a reply. *)
  | Outside_mac_login of { accounts : string list; runtime_ids : string list }
      (** Official clients that keep their sign-in in the keychain report that
          they are not signed in while no open Mac login holds the server
          ({!Mac_login_session}), so what they report says nothing about their
          accounts. One alert for all of them, in place of an
          [Account_needs_person] each. [accounts] are their names, and
          [runtime_ids] the runtimes that use them, each sorted. *)

(** Why the list cannot be read. *)
type unread =
  | Authorization_unreadable
      (** the authorization zone cannot say which running Keepers are the
          operator's, so which assignments their walks hold is unknown *)
  | Lane_registry_being_replaced
      (** a write of runtime.toml is under way, and until it ends nobody can say
          what the completion-review lane calls *)

val current : config:Workspace.config -> now:float -> (alert list, unread) result
(** The alerts that hold at [now]: [Outside_mac_login], then account alerts by
    scope id, then assignment alerts by assignment id, then
    [Verifier_lane_blocked]. The last is read from the published lanes, so a
    server that could publish none does not list it.

    An account is configured when a runtime uses it. A missing key or a home
    that cannot be used is named first; without either,
    {!Runtime_credential_refusal.held_for_person} names the cause, and a payment
    refusal that no answer has followed ({!Runtime_quota_window.read}) names it
    unless the credential was refused. The rest that a payment refusal sets ends
    at a time MASC chose, and the alert outlives it; a release that the provider
    states later clears it. A spent limit without a stated reset is no cause: it
    opens again by itself. A program
    that is not on this computer is no cause, and hides none: an alert that
    held before the program went still holds.
    A refusal held from before is about the key that is gone, and it still
    clears only when a call is answered.

    An assignment is read for the operator Keepers the server is running
    ({!Keeper_registry.is_running}); a stopped Keeper does not dispatch. A
    Keeper's start, stop or restart wakes no reader: the list a reader reads
    then counts it, and the server's notice of the change waits for the next
    rest, commit or stated release. A key file and a Codex home are read when
    the runtime table is loaded, so one repaired with no commit counts from the
    next load on. *)

val accounts_needing_a_person :
  mac_login:(unit -> Mac_login_session.standing) ->
  accounts:Runtime_accounts_view.account list ->
  now:float ->
  alert list
(** The account part of {!current}: [Outside_mac_login] and
    [Account_needs_person]. [mac_login] is asked only when an official client
    that keeps its sign-in in the keychain reported that it is not signed in. *)

val equal : alert -> alert -> bool

val to_json : instance_id:string -> alert list -> Yojson.Safe.t
(** [{"instance_id": ..., "alerts": [...]}]. [instance_id] tells a reader
    which server and workspace the list is about, so a reader that sees a new
    one reads the list as new. Beside its runtime id, a model that is back
    first or that a job calls goes by its own name and the one of its
    account. Accounts can share a name, ids cannot. *)

(** What the operator's desktop is told. An alert is named by its subject,
    the account scope or the assignment: one whose cause, release time or
    Keepers moved is the alert it was and is not told again. *)
type change =
  | Open_at_start of alert list
      (** The first list read since the server started, when it holds any
          alert. Told once, one notice per subject in the subject's slot.
          A start never tells that an alert cleared: the server does not
          know what held before it. *)
  | Raised of alert  (** a read holds an alert the read before did not *)
  | Cleared of alert  (** the read before held an alert this read does not *)

val changes : before:alert list -> after:alert list -> change list
(** [Raised] for each alert of [after] whose subject [before] lacks, in
    [after]'s order, then [Cleared] for each alert of [before] whose subject
    [after] lacks, in [before]'s order. An account that an [Outside_mac_login]
    of [after] names is not cleared: its refusal still holds. *)

val tell_operator : change -> unit
(** Post the change as a desktop notice through {!Notify.notify_operator}.
    It names the fact and the account or the assignment, with the Keepers
    and the release for an assignment, and carries no provider text. [Cleared] names the subject alone: the read
    does not say what cleared it. A subject's notices share one slot, so
    its [Cleared] takes the place of the notice that told it. A click opens
    the Models screen. *)
