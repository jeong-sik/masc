(** Shared Multi_account RBAC test fixture for HTTP/H2/server test suites.

    Creates an isolated temporary tree [root/{base,config,store/external.jsonl}]
    (external store strictly outside [base_path]), bootstraps an [Authz_zone],
    seeds an active [Local_operator] Admin, a [Member] (Worker), a [Player],
    a scoped [Worker] PAT, a [Service_credential], and a [Player_credential]
    via real writers (never hardcoded secret literals), and publishes the zone
    for the dynamic extent of [f] via
    {!Runtime_account_access.For_testing.with_published}. *)

type t =
  { root : string
  ; base_path : string
  ; config_dir : string
  ; store_path : string
  ; log_path : string
  ; zone : Authz_zone.t
  ; workspace_id : Authz_types.Workspace_id.t
  ; admin_user_id : Authz_types.User_id.t
  ; admin_session : Authz_browser_session.Cookie.t
  ; admin_pat : Authz_credential_token.Pat.t
  ; worker_user_id : Authz_types.User_id.t
  ; worker_session : Authz_browser_session.Cookie.t
  ; player_user_id : Authz_types.User_id.t
  ; player_session : Authz_browser_session.Cookie.t
  ; player_credential : Authz_credential_token.Player_credential.t
  ; worker_pat : Authz_credential_token.Pat.t
  ; service_credential : Authz_credential_token.Service_credential.t
  ; login_routes : Login_routes.t
  ; now_ms : unit -> int
  }

val default_now_ms : int

(** Runs [f] with a freshly bootstrapped RBAC installation published into
    {!Runtime_account_access.For_testing.with_published}. When [base_path] is
    supplied, the external store and config directory are placed in a sibling
    temporary directory strictly outside [base_path] and only that sibling
    directory is removed on exit. Must be called inside an Eio loop. *)
val with_fixture
  :  ?base_path:string
  -> ?now_ms:(unit -> int)
  -> ?operator_keepers:string list
  -> (t -> 'a)
  -> 'a

(** Attempts to grant this installation's worker the administrator role. *)
val grant_worker_admin : t -> (Authz_zone.committed, Authz_zone.error) result

(** Stop this installation's log. Its zone cannot be read from then on. *)
val stop_log : t -> unit

(** Publish a temporary zone whose log has stopped. Restore the caller's
    installation when [f] returns or raises. *)
val with_unreadable_zone : (unit -> 'a) -> 'a

(** Convenience wrapper around {!with_fixture} that starts its own [Eio_main.run]
    loop (restoring [Sys.sigchld] afterwards so blocking subprocess tests stay
    unaffected). *)
val with_fixture_eio
  :  ?base_path:string
  -> ?now_ms:(unit -> int)
  -> ?operator_keepers:string list
  -> (t -> 'a)
  -> 'a

(** Builds HTTP request headers for a browser session cookie. Sends [Origin]
    when [origin] is given or [unsafe = true] (omitted on safe requests when
    [origin] is not given so GET requests work on any bound host:port), and
    adds [X-Masc-Csrf-Token] when [unsafe = true]. Never combines [Cookie] and
    [Authorization]. *)
val session_headers
  :  ?origin:string
  -> ?unsafe:bool
  -> Authz_browser_session.Cookie.t
  -> (string * string) list

val admin_headers : ?origin:string -> ?unsafe:bool -> t -> (string * string) list
val worker_headers : ?origin:string -> ?unsafe:bool -> t -> (string * string) list
val player_session_headers : ?origin:string -> ?unsafe:bool -> t -> (string * string) list

val pat_headers : Authz_credential_token.Pat.t -> (string * string) list
val service_headers : Authz_credential_token.Service_credential.t -> (string * string) list
val player_credential_headers : Authz_credential_token.Player_credential.t -> (string * string) list

val admin_actor : t -> string
val worker_actor : t -> string

(** Issues an additional guest [Player] credential for [player_name] in [t.zone]. *)
val issue_player_credential
  :  t
  -> player_name:string
  -> Authz_credential_token.Player_credential.t

(** Registers [engine_name] as an [Operator] Keeper in [t.zone]. *)
val register_operator_keeper : t -> string -> unit

(** Write the registration a verified, Keeper-scoped OAuth callback commits. *)
val register_slack_owner
  :  t
  -> keeper:string
  -> owner:Authz_types.User_id.t
  -> team:string
  -> user:string
  -> app_id:string
  -> Authz_types.Slack_link_id.t

(** The scope of a guest invitation on the current installation. *)
val slack_owner_link : t -> keeper:string -> Authz_record.Hash.t

(** Registers a [Person] Keeper owned by [owner] with [keeper_id] and
    [engine_name] in [t.zone]. *)
val create_person_keeper
  :  t
  -> owner:Authz_types.User_id.t
  -> keeper_id:string
  -> engine_name:string
  -> unit

(** Links a subscription to [owner], makes their Runtime [runtime_id] on it and
    gives it to their Keeper [keeper_id]. No [runtime.toml] declares the
    Runtime, so a turn that asks it for an answer ends there. Once per
    fixture. *)
val assign_runtime
  :  t
  -> owner:Authz_types.User_id.t
  -> keeper_id:string
  -> runtime_id:string
  -> unit
