(** The server endpoint, the credential sent to it, and the planning bodies
    kept for that account.

    Every change of credential or workspace updates the endpoint, tells
    [publish] and drops the kept planning bodies in one step. *)

open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol

type t

val create :
  endpoint:Http_client.endpoint ->
  credential:Local_operator_login.credential_source ->
  publish:(Http_client.endpoint -> unit) ->
  t

val endpoint : t -> Http_client.endpoint
(** The endpoint with the current credential. *)

val set_credential : t -> Local_operator_login.credential_source -> unit
val set_workspace_guard : t -> Http_client.workspace_guard -> unit

val note_auth_methods : t -> epoch:Epoch.t -> stream_epoch:Epoch.t -> Rbac.auth_methods -> bool
(** Record the login methods a health answer named. [false] when a later
    health answer was already recorded or the screens left [epoch]. *)

val uses_discovered_credential : t -> bool
(** The credential was found on this machine, not chosen by the operator. *)

val replace_discovered_credential : t -> Local_operator_login.credential_source -> unit
(** Does nothing when the operator chose the credential. *)

val local_login_endpoint : t -> (Http_client.endpoint, string) result
(** Where to log in as the operator of this machine. An error when the operator
    chose the credential or the server did not offer the login. *)

val accept_local_login : t -> Http_client.credential -> (unit, string) result
(** Use the credential of a finished local login, unless one of the conditions
    of {!local_login_endpoint} stopped holding meanwhile. *)

type planning = Wire_planning.planning_snapshot * Wire_planning.task_backlog_counts

val task_slot :
  t ->
  epoch:Epoch.t ->
  stream_epoch:Epoch.t ->
  Http_client.endpoint * Wire_tasks.task list Http_client.revalidation_slot
(** The endpoint and the slot that keeps the last Tasks body for [epoch]. A read
    in flight when the account changes can finish only into the slot it took. *)

val planning_slot :
  t ->
  epoch:Epoch.t ->
  stream_epoch:Epoch.t ->
  Http_client.endpoint * planning Http_client.revalidation_slot

val forget_planning : t -> unit
