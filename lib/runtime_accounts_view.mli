(** The operator's accounts as typed values: where each account's credential
    lives, the runtimes that use it, the usage windows its provider reported
    and its standing (RFC operator-quota-under-accounts §4.2).
    [GET /api/v1/runtime/accounts] writes its JSON from {!load}, so the REST
    document and any other reader answer one state the same way.

    The usage table is process-local and is not persisted: an account that has
    not reported since {!t.since} is [Not_reported_since_start], never an empty
    or healthy window. Nothing here says whether a provider is available:
    codex-cli 0.156.0's schema tells clients not to infer recovery from
    percentages or reset times, so the numbers stay as reported. *)

type provider_ref =
  { id : string
  ; display_name : string
  }
(** A provider that uses the account. The id is the key a join needs; the
    display name is what the operator wrote to read. *)

type account =
  { label : string
        (** ["account:N"], numbered per read: two reads are two numberings. *)
  ; scope_id : string
        (** The opaque id Setup groups, Runtime and Usage history share. *)
  ; scope : Runtime_quota_window.scope
        (** The scope [scope_id] names, for a reader that looks the scope up
            in a process table ({!Runtime_credential_refusal}). *)
  ; credential_source : Runtime_quota_window.source
        (** A reference to where the credential lives, never the secret. *)
  ; runtime_ids : string list
        (** The runtimes that use this account, the join to the runtime
            document. Empty for an account that only reported usage. *)
  ; credential_state : Runtime_credential_state.t
        (** The best state among the runtimes sharing the account. *)
  ; home_unread : bool
        (** {!Runtime_credential_state.home_unread} of any of them. *)
  ; declared_credential : Runtime_standing.declared_credential
        (** [credential_state], and whether the program of its client is here, as
            [standing] is read against them. *)
  ; providers : provider_ref list
  ; usage : Runtime_provider_usage_window.scope_state
  ; standing : Runtime_standing.standing option
        (** [None] when no runtime uses the account. *)
  ; account_fact_noted_at : float option
        (** {!Runtime_standing.account_fact_noted_at} of the same reading. *)
  }

type t =
  { since : float
        (** When this process's usage table was created: every
            [Not_reported_since_start] means nothing heard since then. *)
  ; accounts : account list
  }

val load : now:float -> t
(** One read of the operator's accounts: every configured quota scope, in
    first-appearance order, then any scope that reported and is no longer
    configured. A person's scope is not one of them. Each account's standing
    is read against the same account facts and rest. *)
