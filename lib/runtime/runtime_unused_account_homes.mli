(** The account homes of the operator that runtime.toml does not declare.

    A login through a client row makes a new home under
    [<runtime root>/official-clients/<client>/<account id>]
    ({!Runtime_account_home_layout.home}) and the operator adds it to
    runtime.toml afterwards; a home whose login was never added, or whose
    provider was removed, stays on disk with nothing pointing at it. These
    functions list such homes and remove one. They read and remove only the
    homes of the operator's runtime root: a person's homes are under
    [accounts/] and never listed.

    A home is declared when a path of [declared] names it, by its spelling or
    by its real path. The functions call the system directly; a caller in a
    fiber runs them on a system thread. *)

type entry =
  { client : Runtime_account_home_layout.client
  ; account_id : string
  ; home : string  (** As {!Runtime_account_home_layout.home} spells it. *)
  ; modified : float  (** The home directory's modification time. *)
  }

(** The wire name of a client, its directory name under [official-clients]. *)
val client_to_string : Runtime_account_home_layout.client -> string

val client_of_string : string -> Runtime_account_home_layout.client option

val declared : Runtime_schema.config -> string list
(** The homes the accounts of runtime.toml run on, those they inherit from the
    environment of this server among them. *)

(** The homes under [runtime_root] that no path of [declared] names, newest
    first. Only what a login makes counts: a directory of this user that no
    other user reaches, in a client folder and an [official-clients] folder of
    the same kind, none of them a link. A client folder that is not there, or
    not such a folder, lists nothing. *)
val list : runtime_root:string -> declared:string list -> (entry list, string) result

type refusal =
  | Not_a_home  (** No home of this client has this id. *)
  | Declared  (** A provider of runtime.toml declares this home. *)
  | Unreadable of string

val refusal_message : refusal -> string

(** The home of [account_id] of [client], when it is a home {!list} lists. *)
val unused_home :
  runtime_root:string ->
  declared:string list ->
  Runtime_account_home_layout.client ->
  account_id:string ->
  (string, refusal) result

(** Removes the directory [home] and everything in it, links included and not
    followed, and syncs the directory it was in. *)
val remove : string -> (unit, string) result
