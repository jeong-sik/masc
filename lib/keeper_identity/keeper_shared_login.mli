(** One login of a service that several Keepers use.

    The tokens are in one file and no Keeper holds a copy: many services
    replace the refresh token on every renewal, and a copy of the old one is
    dead from then on. A record per Keeper says that it uses the login. The
    record alone decides where the Keeper's token comes from, so a token left
    in its own secrets by an interrupted change is never read.

    This module reads and writes files. What may be written, and in which
    order, is {!Login_sharing_laws}'s, and one change at a time is
    {!Keeper_oauth_pending}'s. *)

type t =
  { access_token : string
  ; expires_at : float option
  ; refresh_token : string option
  ; client : Keeper_oauth_client_store.stored_binding
        (** The client the login used: only that one may renew it. *)
  ; moving : bool
        (** This is a copy of a login that a Keeper still has in its own secrets.
            Until a Keeper has a record, the login has not moved here: its owner
            renews it, and a second user would renew it from two places. *)
  }

val identity_dirname : string

val identity_dir : base_path:string -> string
(** [<base_path>/.masc/]{!identity_dirname}. *)

val load :
  base_path:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  (t option, string) result
(** From [identity/logins/[<account>/]<provider_id>.json]. [Ok None] is only a
    file that is not there. *)

val save :
  base_path:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  t ->
  (unit, string) result
(** All of it in one rename, mode 0600. *)

val delete :
  base_path:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  (unit, string) result
(** [Ok] when there was nothing to delete. *)

val accounts :
  base_path:string -> provider_id:string -> (Keeper_oauth_account.t list, string) result
(** The names under which a service has a shared login. *)

val moved_here :
  users:(string list, string) result -> (t option, string) result -> (t option, string) result
(** What {!load} found, without a copy that a stopped change left behind:
    [moving], and nobody uses it. A new login may take its place. When who uses
    it cannot be read, a [moving] login is an [Error]: it may be such a copy. *)

val end_move :
  base_path:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  (unit, string) result
(** Drop [moving] from a login that a Keeper uses. Run it before the Keeper's
    record goes: with nobody left, the mark would make a login that the service
    still takes look like a copy, and nobody could join or revoke it. *)

val end_moves_of : base_path:string -> keeper:string -> (unit, string) result
(** {!end_move} for every login that the Keeper uses. *)

val login_files : base_path:string -> string list
(** The files of every shared login of the workspace, for the code that hides
    their values. A folder that does not list has none. *)

val secret_values : string -> string list
(** The tokens and the client secret in the text of such a file. A text that
    does not read as a login gives every string in it, or the text itself. *)

(** {1 Which Keepers use it} *)

val used_by :
  base_path:string ->
  keeper:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  (bool, string) result
(** Whether the Keeper's record is there. A record that cannot be looked for is
    an [Error], never [false]: the Keeper's old account would come back. *)

val users :
  base_path:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  (string list, string) result
(** Every Keeper with a record, by the name the record carries, sorted. One
    record that does not read makes it an [Error]. *)

val write_use :
  base_path:string ->
  keeper:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  (unit, string) result

val clear_use :
  base_path:string ->
  keeper:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  (unit, string) result

val uses_dir : base_path:string -> keeper:string -> string
(** Where every record of one Keeper is, for the code that deletes the Keeper. *)
