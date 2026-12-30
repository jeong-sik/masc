(** The tokens of one Keeper's account, wherever they are kept: in the
    Keeper's own secrets, or in a login that several Keepers share.

    The attachment says which ({!Keeper_oauth_pending.attachment_place}), so a
    token is never read from one place and its renewal written to the other. *)

val access_token :
  provider:Keeper_oauth_provider.t ->
  Keeper_oauth_pending.attachment ->
  (string, string) result

val expires_at :
  provider:Keeper_oauth_provider.t -> Keeper_oauth_pending.attachment -> float option
(** [None] when nothing says how old the token is. *)

val refresh_token :
  provider:Keeper_oauth_provider.t ->
  Keeper_oauth_pending.attachment ->
  (string option, string) result
(** [Ok None] when the login has nothing to renew it with: the service gave no
    refresh token, or its file is empty. *)

val client :
  provider:Keeper_oauth_provider.t ->
  Keeper_oauth_pending.attachment ->
  (Keeper_oauth_client_store.stored_binding option, string) result
(** The client the login used. *)

val one_login_for_all :
  provider:Keeper_oauth_provider.t -> Keeper_oauth_pending.attachment -> string option
(** For a refusal that only a new login fixes: how many Keepers share the login,
    and that one new login is enough. Each of them meets the same refusal and
    would otherwise ask the operator for a login of its own. [None] when no
    other Keeper uses it. *)

val store_renewed :
  provider:Keeper_oauth_provider.t ->
  Keeper_oauth_pending.attachment ->
  Keeper_oauth_flow.tokens ->
  (unit, string) result
(** A renewal that brought no refresh token keeps the one on file. *)

val token_now :
  base_path:string ->
  keeper_name:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  (string option, string) result
(** {!access_token} for a caller that makes one request with it and renews
    nothing. [Ok None] when the Keeper has no login of its own and uses no
    shared one. *)

val its_own_login :
  base_path:string ->
  keeper_name:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  (Keeper_shared_login.t option, string) result
(** The login in the Keeper's own secrets, whatever the Keeper uses now.
    [Ok None] when there is no access token. An [Error] when a part of it does
    not read, or when no client is on record for it: nobody could renew it. *)

val own_env_value :
  base_path:string -> keeper_name:string -> name:string -> (string, string) result
(** One value of the Keeper's own secret env. A variable of this name in masc's
    own environment cannot reach it, since only the secret store is read. *)

(** {1 Changing where a token is} *)

val cleared_env_names :
  provider:Keeper_oauth_provider.t -> account:Keeper_oauth_account.t -> string list
(** Names cleared by a successful [Clear_own], also used by the disconnect
    receipt. A bearer filed by the operator stays in its environment entry. *)

val perform :
  base_path:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  write_login:(unit -> (unit, string) result) ->
  string Login_sharing_laws.step ->
  (unit, string) result
(** One step of {!Login_sharing_laws}'s orders, by Keeper name. Run under
    {!Keeper_oauth_pending.change}. Repeating a step that was done is not an
    error. *)

(** {1 Places} *)

val keeper_dir : base_path:string -> keeper_name:string -> under:string -> string
(** [<identity dir>/<under>/<keeper>]. *)

val keeper_file :
  base_path:string ->
  keeper_name:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  under:string ->
  string

val provider_file_suffix : string
val clients_dir : base_path:string -> keeper_name:string -> string

val client_binding_path :
  base_path:string ->
  keeper_name:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  string
(** The record of the client a Keeper's own login used. *)
