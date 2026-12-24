(** Durable provider reports for exact daily Usage observations. The scope
    identifier is an opaque digest of the quota scope; raw scope material is
    never written to this store or returned by {!read_response}. *)

val read_permission : Masc_domain.permission
(** The permission the runtime documents that hold the operator's account
    usage take. Admin only (RFC
    operator-quota-under-accounts §4.2): the usage of the accounts the
    operator fleet runs on is not shown to other members. *)

val scope_id : Runtime_quota_window.scope -> string
(** The opaque identity of a quota scope, as both this store and the
    [provider_usage_windows] rows of [/api/v1/runtime/accounts] name it. One
    digest from [Runtime_quota_window.scope_id], so history, current windows
    and Setup groups agree; readers compare it and never recompute it.
    A credential-location scope is not an authenticated provider account ID. *)

val install : Workspace.config -> unit
(** Register the server-side sink before runtimes begin reporting. *)

val restore :
  Workspace.config ->
  now:float ->
  scopes:Runtime_quota_window.scope list ->
  (unit, string) result
(** Put the stored reports of the last fourteen UTC days back in the
    in-memory usage table for [scopes], as {!Runtime_provider_usage_window.restore}
    describes, choosing them as
    {!Runtime_provider_usage_history_projection.stored_reports} does. Stored
    reports of a scope not in [scopes] stay on disk only. A source whose
    latest complete report was not read whole is logged and nothing of it is
    put back, so its scope starts as one that has not reported that source.
    Nothing is written
    to the store. [Error] when the store cannot be read; the table is then
    left as it was. Called once at start, before runtimes report. *)

type window = One_day | Seven_days | Fourteen_days
(** The UTC day windows the history answers for. *)

val window_of_days : int -> window option
(** The window a [days] query names; [None] for any other count. *)

val days_of_window : window -> int

val read_response :
  Workspace.config ->
  now:float ->
  window:window ->
  (Runtime_provider_usage_history_projection.response, string) result
(** What GraphQL [Query.providerUsageHistory] answers from. *)
