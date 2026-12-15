(** What the operator is told only a person can clear (RFC
    a-stuck-keeper-spills-to-a-spare-lane-and-the-operator-is-told, 제안 2).

    The list is read from process state each time it is asked for and is not
    stored. It names facts and the account scope or assignment they are about;
    it carries no provider text. *)

(** Why a configured account needs a person (제안 2 가). *)
type account_cause =
  | Credential_rejected
      (** the provider refused the credential: a 401, or an official client
          whose login ended *)
  | Every_request_refused
      (** the smallest request was refused too: a spend-limit 400 lands here,
          a single malformed request does not *)
  | Key_unreadable  (** the account's configured key cannot be read *)

type alert =
  | Account_needs_person of
      { scope_id : string
      ; runtime_ids : string list
            (** The runtimes that use the account, as the operator named
                them, sorted: [scope_id] is opaque, so these say which
                account. *)
      ; cause : account_cause
      }
      (** One per account scope, however many runtimes share it. *)
  | No_callable_candidate of
      { assignment_id : string
      ; release_at : float  (** Unix seconds: the earliest stated release *)
      ; release_runtime_id : string  (** the candidate that releases then *)
      ; keepers : string list  (** the running operator Keepers on it, sorted *)
      }
      (** 제안 2 나: every candidate an operator Keeper's walk on this
          assignment holds, spare candidates included, rests until a time its
          provider stated, so the walk calls nothing. *)

(** The list cannot be read: the authorization zone cannot say which running
    Keepers are the operator's, so which assignments their walks hold is
    unknown. *)
type unread = Authorization_unreadable

val current : config:Workspace.config -> now:float -> (alert list, unread) result
(** The alerts that hold at [now]: account alerts by scope id, then
    assignment alerts by assignment id.

    An account is configured when a runtime uses it. Its key counts as
    unreadable when {!Runtime_credential_state.key_missing} says so; otherwise
    {!Runtime_credential_refusal.held_for_person} names its cause. A missing
    key is named first: a refusal held from before is about the key that is
    gone, and it still clears only when a call is answered.

    An assignment is read for the operator Keepers the server is running
    ({!Keeper_registry.is_running}); a stopped Keeper does not dispatch. A
    Keeper's start, stop or restart wakes no reader: the list a reader reads
    then counts it, and the server's notice of the change waits for the next
    rest, commit or stated release. A key file removed or restored with no
    commit is read the same way. *)

val equal : alert -> alert -> bool

val to_json : instance_id:string -> alert list -> Yojson.Safe.t
(** [{"instance_id": ..., "alerts": [...]}]. [instance_id] tells a reader
    which server and workspace the list is about, so a reader that sees a new
    one reads the list as new. *)
