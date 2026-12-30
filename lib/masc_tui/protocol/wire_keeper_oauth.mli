(** A Keeper's service account wire codecs: OAuth providers, sign-in, and the GitHub identity. *)

val oauth_providers_path : string
val oauth_attached_tools_path : keeper:string -> string
val oauth_attempt_status_path :
  keeper:string -> provider:string -> attempt_id:string -> string
val oauth_login_path : keeper:string -> string
val oauth_identity_refresh_path : keeper:string -> string
val oauth_identity_switch_path : keeper:string -> string
val oauth_disconnect_path : string
val github_identity_path : keeper:string -> string
val github_login_path : keeper:string -> string
val github_token_path : keeper:string -> string

type oauth_provider_row = {
  id : string;
  label : string;
  app_state_kind : string;
  problem : string option;
  callback_url : string option;
}

type oauth_providers_snapshot = {
  providers : oauth_provider_row list;
  callback_url : string option;
  callback_problem : string option;
}

(** One account of a service a Keeper holds a catalog for. *)
type oauth_attached_account =
  | Account_held of {
      account : string;
      tool_count : int;
      login_ended_at : float option;
      shared_by : int option;
    }
      (** [login_ended_at] is when masc learned that only a new login brings
          the account back. [shared_by] is how many Keepers use the login
          together; [None] when it is this Keeper's alone, or when who uses it
          could not be read. *)
  | Account_unreadable of { account : string; problem : string }

(** A service's accounts, or why its account folders could not be listed: an
    unlisted service may hold accounts besides [default]. *)
type oauth_attached_accounts =
  | Accounts_listed of oauth_attached_account list
  | Accounts_unlisted of string

(** Where a service's switch stands for a Keeper. Off keeps the login and
    keeps the service's tools out of the Keeper's turns. *)
type oauth_switch =
  | Switch_on
  | Switch_off
  | Switch_unreadable of string
      (** The server could not read its switch file, and refuses a change
          until it can. *)
  | Switch_not_connected
      (** The Keeper holds no account of the service, so there is nothing to
          turn. *)
  | Switch_unreported
      (** The row says nothing of a switch: the service's declaration does
          not read. *)

type oauth_attached_provider = {
  provider : string;
  provider_label : string;
  attached : bool option;
      (** Whether the [default] account is attached; [tools] are its. [None]
          when the server could not read that, and [problem] says why. *)
  accounts : oauth_attached_accounts;
      (** Every account holding a catalog, [default] first. A row of a
          service that keeps one login lists none. *)
  app_state_kind : string;
  switch : oauth_switch;
  also_on : string list;
  discovered_at : float option;
  tools : string list;
  problem : string option;
}

type oauth_attached_tools_snapshot = {
  keeper : string;
  providers : oauth_attached_provider list;
}

type oauth_attempt_state =
  | Oauth_completed
  | Oauth_active
  | Oauth_settled_other
  | Oauth_other of string

val classify_oauth_attempt_kind : string -> oauth_attempt_state

type oauth_attempt_status = {
  kind : string;
  expires_in : float option;
      (** Seconds of consent left when the server answered; only an attempt
          awaiting consent carries them. *)
  detail : string option;
}

type oauth_login_result =
  | Oauth_login_exchange of {
      provider : string;
      provider_label : string;
      authorize_url : Masc_tui_core.External_url.t;
      attempt_id : string;
      expires_in : float option;
          (** Length of the consent window in seconds. *)
    }
  | Oauth_login_direct of {
      provider : string;
      provider_label : string;
      tool_count : int;
      message : string;
    }

type github_auth_probe = {
  authenticated : bool;
  login : string option;
  scopes : string list;
  error : string option;
}

type github_identity_observation = {
  keeper : string;
  hostname : string;
  config_dir : string;
  projected_token_env_names : string list;
  stored : github_auth_probe;
  effective : github_auth_probe;
  effective_probe_scope : string;
  checked_at_unix : float;
}
val decode_oauth_providers :
  Yojson.Safe.t -> (oauth_providers_snapshot, string) result
val decode_oauth_attached_tools :
  Yojson.Safe.t -> (oauth_attached_tools_snapshot, string) result
val decode_identity_switch :
  keeper:string -> provider:string -> enabled:bool ->
  Yojson.Safe.t -> (unit, string) result
val decode_identity_refresh :
  keeper:string -> provider:string -> account:string ->
  Yojson.Safe.t -> (unit, string) result
(** A refresh returns the discovered catalog for one account. An empty
    list is a valid observation, an absent list is not. *)

type login_after_detach =
  | Login_left_at_service
  | Shared_login_stays
  | No_login_of_masc

type detach_warning =
  | Disconnect_record_unconfirmed
  | Registration_reset_unconfirmed
  | Revocation_unconfirmed

type oauth_disconnected = {
  login : login_after_detach;
  warnings : detach_warning list;
}

val decode_oauth_disconnected :
  keeper:string -> provider:string -> account:string ->
  Yojson.Safe.t -> (oauth_disconnected, string) result
(** Validate the local deletion independently of the audit file and
    registration reset. This TUI never asks the provider to revoke. *)

val decode_oauth_attempt_status :
  Yojson.Safe.t -> (oauth_attempt_status, string) result
val decode_oauth_login_result :
  Yojson.Safe.t -> (oauth_login_result, string) result
val decode_github_identity :
  Yojson.Safe.t -> (github_identity_observation, string) result

val default_account : string
(** The account a request names by leaving [account] out. *)

val oauth_account_name : oauth_attached_account -> string

val accounts_apart : oauth_attached_accounts -> oauth_attached_account list
(** The accounts worth a row each: all of a listed service's accounts when one
    is not {!default_account} or one does not read, so its trouble shows and it
    can be refreshed or detached by name. Empty otherwise. *)

val account_scoped : provider:string -> account:string -> string
(** [provider], with [account] after it unless it is {!default_account}. *)

val encode_oauth_provider_body : provider:string -> account:string -> Yojson.Safe.t
(** [account] is left out of the body for {!default_account}. *)

val encode_oauth_switch_body : provider:string -> enabled:bool -> Yojson.Safe.t
val encode_oauth_disconnect_body :
  keeper:string -> provider:string -> account:string -> Yojson.Safe.t
val encode_github_token_body :
  token:string -> ?hostname:string -> unit -> Yojson.Safe.t
