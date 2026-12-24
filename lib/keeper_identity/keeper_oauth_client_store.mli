(** Which OAuth client redeems a Keeper's codes and refresh tokens.

    A public client identified by a Client ID Metadata Document uses that
    document's HTTPS URL as its client id. Renewal uses the exact URL that
    received the grant, even if the current deployment URL changes.

    An app an operator made at the provider belongs to the install. One per
    {!Keeper_oauth_provider.client_group} and account name: providers behind
    the same authorization server share it, so one Google app answers for all
    its Workspace resources. An account name files an app apart because some
    apps sign in only one account -- a Google app made in personal mode
    authorizes only the Google account that made it. The default account's
    app is [identity/apps/<group>.json] and any other account's
    [identity/apps/<account>/<group>.json]. The account name is the
    install's, not a Keeper's: two Keepers that both name an account [work]
    use the same [work] app.

    A client this install registered (RFC 7591) belongs to the login that
    registered it. Each dynamic registration creates a fresh client,
    naming the callback this server answers at right now. A registered client
    is never reused by a later login: its redirect URI is the one in force
    when it was made. Measured on 2026-11-02, after the server moved from
    [http://127.0.0.1:8935] to a public base URL, 27 of the 48 clients this
    install had kept answered the authorize step with an error for the public
    callback while accepting the loopback one, and three more had been
    deleted by their provider.

    The cost is one registration per login at the provider. This install keeps
    no registration management credentials (RFC 7592), so those records are
    never deleted from this side.

    Whichever client a login used is written beside that Keeper's tokens, at
    a path the caller names, because a refresh token is bound to the client
    it was issued to. Renewing with any other client is refused by the
    provider.

    Client ids are not secrets -- they travel in a browser URL on every login.
    Secrets are kept in the same 0600 files and never rendered. *)

module App : sig
  type t = {
    client_id : string;
    client_secret : string option;
        (** Absent when the provider issued the app without one. *)
    scopes : string list;
        (** What to ask for instead of everything the service publishes.
            The app is the authority on what it may be granted: a request
            for a scope it does not declare is refused. Empty means ask for
            what the service publishes. *)
  }
end

module Registered : sig
  type t = {
    client_id : string;
    client_secret : string option;
        (** [None] is a public client, which is what most providers answer
            registration with. *)
    secret_expires_at : float option;
        (** Unix seconds at which the secret lapses, as registration dated
            it. [Some 0.] is the server saying it never does. [None] beside a
            secret is a server that stated no deadline, although RFC 7591
            section 3.2.1 requires one. *)
  }
end

(** An operator app and the account name it is filed under. *)
type filed_app = {
  account : Keeper_oauth_account.t;
  app : App.t;
}

(** The client a login is using. *)
type login_client =
  | Operator_app of filed_app
  | Metadata_document of { client_id : string }
  | Registered of Registered.t

val login_client_id : login_client -> string
val login_client_secret : login_client -> string option

(** {1 Operator apps} *)

val app_path :
  identity_dir:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  string
(** [<identity_dir>/apps/<client_group>.json] for the default account and
    [<identity_dir>/apps/<account>/<client_group>.json] for any other
    ({!Keeper_oauth_account.within}). The group is one path component,
    checked when the declaration was read. *)

val app_accounts :
  identity_dir:string
  -> provider:Keeper_oauth_provider.t
  -> (Keeper_oauth_account.t list, string) result
(** The account names with an app file for this provider's group, default
    first. A file that is there but unreadable is listed: {!load_app} says
    what is wrong with it. An [Error] when the apps directory cannot be
    listed, so an app filed there is not silently left off the list. *)

val load_app :
  identity_dir:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  (App.t option, string) result
(** That account's own app. [Ok None] means none is on file. An [Error] is a
    file that could not be read or decoded, and is not the same as none:
    writing over it would replace credentials that may still be good. *)

val app_for_login :
  identity_dir:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  (filed_app option, string) result
(** The app a login as [account] starts with: its own, or the default
    account's when it has none on file. [Ok None] leaves identification to
    discovery. An [Error] from the account's own file
    stops here rather than falling through to the default app. *)

val save_app :
  identity_dir:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  App.t ->
  (unit, string) result

(** {1 The client a login used} *)

type binding =
  | Bound_to_app of { client_id : string; app_account : Keeper_oauth_account.t }
      (** The login used the operator's app filed under [app_account]. Its
          secret is read from that app when it is needed, so an operator who
          rotates the secret of the same app does not strand the Keepers that
          logged in with it. The record of the default account's app has no
          [app_account]; a record naming ["default"] is refused. *)
  | Bound_to_metadata_document of { client_id : string }
      (** The original public document URL. There is no client secret. *)
  | Bound_to_registered of Registered.t
      (** The login registered this client for itself. *)

type stored_binding = {
  binding : binding;
  issuer : string option;
      (** Authorization server issuer that minted this login's grant
          (SEP-2352). [None] on bindings written before issuer recording;
          when present, renewals and revocations refuse a different issuer. *)
}

val binding_of_login_client : login_client -> binding

val stored_binding_to_json : stored_binding -> Yojson.Safe.t

val stored_binding_of_json : path:string -> Yojson.Safe.t -> (stored_binding, string) result
(** As strict as {!load_binding}. [path] only names the file in the error. *)

val load_binding : path:string -> (binding option, string) result
(** Strict: an unknown kind, an unknown field, a [null] or a blank string is an
    [Error], never a different binding. *)

val load_binding_record : path:string -> (stored_binding option, string) result
(** Like {!load_binding}, preserving the recorded [issuer] when present. *)

val save_binding : ?issuer:string -> path:string -> binding -> (unit, string) result
(** Written whole and then renamed, so a reader finds the previous binding
    or this one, never half of either. When [issuer] is supplied and non-blank,
    it is recorded alongside the binding. *)

val delete_binding : path:string -> (unit, string) result
(** Removing a binding that is not there is not an error. *)

(** {1 Per-provider CIMD rejection tracking} *)

val cimd_rejected :
  identity_dir:string ->
  provider:Keeper_oauth_provider.t ->
  client_id:string ->
  bool
(** [true] when this provider previously rejected [client_id] (our public
    Client ID Metadata Document URL) with [invalid_client]. Changing the
    deployment's document URL automatically yields [false] so the new URL is
    tried again. *)

val mark_cimd_rejected :
  identity_dir:string ->
  provider:Keeper_oauth_provider.t ->
  client_id:string ->
  now:float ->
  (unit, string) result
(** Durably record that [provider] refused [client_id] so the next login
    automatically falls back to dynamic client registration. *)

val clear_cimd_rejected :
  identity_dir:string ->
  provider:Keeper_oauth_provider.t ->
  (unit, string) result
(** Clear any recorded CIMD rejection for [provider] (no-op if absent). *)

val secret_expired : Registered.t -> now:float -> bool
(** Whether the deadline registration stated for this secret is behind us.
    A public client, a secret dated [0.] and a secret with no stated deadline
    are not expired: the provider's answer to a renewal decides those. *)

type redeem_error =
  | Not_bound
      (** No record of which client this Keeper's login used. *)
  | Binding_unreadable of string
  | App_unreadable of string
  | App_gone of { client_id : string }
      (** The login used an app that is no longer on file. *)
  | App_replaced of { bound : string; current : string }
      (** The app on file is a different app from the one the login used. *)
  | Registration_lapsed of { client_id : string }
  | Issuer_changed of { bound : string; current : string }
      (** The authorization server discovered now does not match the issuer
          that minted this binding's tokens. *)

val needs_a_new_login : redeem_error -> bool
(** Whether only logging in again clears it. A file that does not read is the
    operator's to repair. *)

val redeem_error_to_string : redeem_error -> string

val redeeming_client :
  identity_dir:string ->
  provider:Keeper_oauth_provider.t ->
  binding:binding ->
  now:float ->
  (string * string option, redeem_error) result
(** The original login's id and optional secret. Only a binding to an
    operator app consults the app filed under the recorded account. *)

val redeeming_client_for_issuer :
  identity_dir:string ->
  provider:Keeper_oauth_provider.t ->
  stored:stored_binding ->
  expected_issuer:string ->
  now:float ->
  (string * string option, redeem_error) result
(** Like {!redeeming_client}, refusing with {!Issuer_changed} when [stored]
    records an issuer that does not match [expected_issuer]. *)

val write_whole : string -> string -> (unit, string) result
(** Atomically write [contents] to [path] via a unique 0600 temporary file in
    [Filename.dirname path], creating missing parent directories with mode
    0700. *)

val remove_file : string -> (unit, string) result
(** Removing a file that is not there is not an error. *)

(** {1 Strict readers}

    For the other files of a login. An absent optional field is [None]. A field
    of the wrong type, [null] included, is an [Error], and so is a field that is
    not in [allowed]. *)

val read_json : allowed:string list -> string -> ((string * Yojson.Safe.t) list option, string) result
(** [Ok None] is only a path that does not exist. *)

val object_fields :
  allowed:string list -> path:string -> Yojson.Safe.t -> ((string * Yojson.Safe.t) list, string) result

val required_string :
  path:string -> (string * Yojson.Safe.t) list -> string -> (string, string) result

val optional_string :
  path:string -> (string * Yojson.Safe.t) list -> string -> (string option, string) result

val optional_float :
  path:string -> (string * Yojson.Safe.t) list -> string -> (float option, string) result
