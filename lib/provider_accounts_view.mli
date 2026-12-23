(** The provider accounts of a person and the Runtimes on them, as typed
    values: what [GET /api/v1/auth/provider-accounts] answers without its
    JSON. The REST answer ({!Auth_preview.provider_accounts}) is written from
    {!load}, so the states it names are these constructors and nothing else. *)

(** What a use of a key account finds at its key file. *)
type key_state =
  | Key_readable
  | Key_missing
  | Key_unreadable
  | Key_not_looked_at
      (** The place of the file was not looked at; the reason is in the log,
          where the paths of the server may be named. *)

type kind =
  | Login
  | Key of key_state

(** What stopped on an account and blocks it: a removal at the stage it
    stayed, or the start of a replacement of its key. An account with both
    shows the removal only. *)
type blocked =
  | Removal_start_given_up
  | Removal_key_not_removed
  | Removal_home_not_removed
  | Replacement_start_given_up

type account =
  { provider_account_id : string
  ; integration_id : string
  ; kind : kind
  ; blocked : blocked option
  }

(** Why the account of a Runtime cannot be asked now for what its record says. *)
type unread =
  | Unread_configuration_unavailable  (** The runtime.toml could not be read. *)
  | Unread_template_not_declared
      (** It no longer declares the integration of the account. *)
  | Unread_not_materialized
      (** {!Runtime_person_template.question} refuses what the record says. *)

type runtime =
  { runtime_id : string
  ; provider_account_id : string
  ; asked : Authz_runtime_event.asked
      (** The model, the effort and the thinking switch of its record. *)
  ; unread : unread option  (** [None]: the account can be asked for it. *)
  }

type t =
  { accounts : account list
  ; runtimes : runtime list
  }

(** Every constructor of {!blocked} and {!unread}, for a schema that lists
    them. {!kind} carries a key state, so it has no such list. *)
val all_blocked : blocked list
val all_unread : unread list

(** The accounts of [user_id] that a list shows, in the order of their ids,
    and the Runtimes they own on the accounts a turn would be let onto.
    [runtime_root] is the person's runtime root, where key files are looked
    at. [config] is the runtime.toml of the workspace, [None] when it could
    not be read. *)
val load
  :  runtime_root:string
  -> config:Runtime_schema.config option
  -> Authz_state.t
  -> Authz_types.User_id.t
  -> t

(** The person has no membership: the admission that made an active principal
    made its membership in the same record, so none is a log this build did
    not write. *)
type error = No_membership

(** What a caller is told of an {!error}. *)
val error_message : error -> string

(** {!load} for the person [user_id] the way the REST list reads it: the
    namespace of their admission names the runtime root under [base_path],
    and the runtime.toml of the workspace is read from [base_path] ([None]
    when it could not be read, so every Runtime is unread). *)
val load_of_person
  :  base_path:string
  -> Authz_state.t
  -> Authz_types.User_id.t
  -> (t, error) result

(** {1 What changes the list}

    The dashboard and the TUI read the list again when the server says it
    may have changed (RFC a-notice-names-the-read-that-changed 3.7). *)

(** Whether a state the authorization zone published can change what
    {!load} answers to a person who read it already. A block can: a blocked
    account hides its Runtimes. So can a record of the accounts, of their
    removals, of the Runtimes and of the people. *)
val changes_the_list : Authz_zone.publication -> bool

(** [subscribe_changed changed] calls [changed] after each zone publication
    for which {!changes_the_list} holds, and after each change of a key file
    ({!Runtime_key_account_files.subscribe_written}). Whether an account can
    still be asked for the model of its Runtime is up to the runtime.toml, whose
    change the server announces already. It returns the removal of both
    subscriptions.

    [changed] runs on the writer, inside the zone or on the fiber of the
    key file, so it must not block or suspend. *)
val subscribe_changed : (unit -> unit) -> unit -> unit
