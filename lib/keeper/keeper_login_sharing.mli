(** Which Keepers use one login of a service: start one that several use, join
    one, log in to it again, and delete it.

    What is allowed and the order of the writes are {!Login_sharing_laws}'s.
    Every change is decided and written under the lock of
    {!Keeper_oauth_pending}, so nothing it was decided on has changed by then,
    and a refusal writes nothing. Nothing here talks to a service. *)

type may_use = string -> (unit, string) result
(** Whether the operator may put a login on a Keeper. An [Error] is why not. It
    is asked under the lock and must be short local I/O. *)

type joined =
  { users : string list  (** Every Keeper that uses the login now, sorted. *)
  ; came : string list  (** Those of them that came to use it by this change. *)
  ; stopped : string option
        (** Why the change ended before every chosen Keeper had joined. The ones
            that did not join have what they had; {!share} again adds them. *)
  }

val not_joined : joined -> string list -> string list
(** Those of the chosen Keepers that do not use the login after all. *)

val before_login :
  base_path:string ->
  may_use:may_use ->
  keeper:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  others:string list ->
  (unit, string) result
(** Whether a login that [keeper] starts now could be stored, so that nobody
    goes to the service's page for nothing. {!store_finished} asks again. *)

val store_finished :
  base_path:string ->
  may_use:may_use ->
  provider:Keeper_oauth_provider.t ->
  finished:Keeper_oauth_session.finished ->
  its_own:(Keeper_oauth_pending.credential_write -> (unit, string) result) ->
  (joined Keeper_oauth_pending.storing, string) result
(** Where the tokens of a finished login go, for the [decide] of
    {!Keeper_oauth_pending.publish_login}. A Keeper that already uses the shared
    login of this name replaces it, for everybody that uses it. With others
    chosen, a new shared login starts, unless the name is taken: overwriting it
    would move its Keepers to another account without a word. Otherwise the
    login is the Keeper's own, written by [its_own]. *)

type source =
  | The_login_of of string
      (** The Keeper's own login becomes a shared one. Joins the shared login
          when that Keeper already uses it. *)
  | The_shared_login

val share :
  base_path:string ->
  may_use:may_use ->
  source:source ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  keepers:string list ->
  (joined, string) result
(** Let [keepers] use a login that was made already, with no browser. A
    renewal of it that is not answered yet is waited for: a copy of the refresh
    token it spent would be dead. *)

type held =
  | No_login
  | Its_own  (** Choosing the Keeper replaces this login. *)
  | The_shared_one
  | Not_known of string  (** Why what it holds could not be read. *)

val held :
  base_path:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  string ->
  held
(** What a Keeper holds under this name, to say before it is chosen. *)

type outcome =
  | Deleted of (Keeper_shared_login.t option, string) result
      (** What was deleted, only for asking the service to revoke it. It must
          never be serialized. [Ok None] when it was a copy whose owner still
          uses the login. *)
  | Still_there of
      { why : string
      ; users : string list  (** The Keepers that use it as before. *)
      }
      (** The change ended before the login was deleted. {!delete} again goes on. *)

type deleted =
  { former_users : string list  (** The Keepers that this change took off. *)
  ; outcome : outcome
  }

val delete :
  base_path:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  (deleted, string) result
(** Take every Keeper off and then delete the login. The other order could
    leave a record behind, and the next login of this name would be given to a
    Keeper that nobody chose. *)

val give_tools :
  base_path:string ->
  account:Keeper_oauth_account.t ->
  catalog:Keeper_identity_tools.catalog ->
  string list ->
  (string * string) list
(** Write the service's tool list down for Keepers that use the login. The
    answer names each Keeper that did not get it, and why. *)

val tools_of :
  base_path:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  string list ->
  Keeper_identity_tools.catalog option
(** The tool list of the first of these Keepers that has one. *)
