(** Answers the requests a worker lists for its host: records, web search, exact calls, and questions to the operator. *)

val register_exact_runner : authorize_request:Lane_addon_exact.execution_authority -> Lane_addon_exact.runner -> unit(** Server-owned runner and mandatory host execution authority for packages'
    exact-output requests, registered together before
    configuration maintenance. The authority binds the pure output validator
    and typed admission class to the original request; worker data cannot select
    provider priority. Without it a declared installation's exact
    request ends its host request cycle with [no_exact_runner]. Retirement
    cancels its current exact call independently of worker cleanup; a pending
    provider outcome is not replayed and no later request is dispatched. *)

val register_web_search_runner :
  (access:Lane_addon_sources.access -> query:string -> limit:int option ->
   (Lane_addon_search_result.result, string) result) -> unit
(** Server-owned secret-free web-search runner for packages' [web_search]
    requests, registered before configuration maintenance. The runner wraps
    the host tool's provider chain — credentials, cache identity and rate
    limit stay host-side; the envelope the port carries has no secret.
    [access] is the installation's source, which decides whether the keys
    of the host are sent.
    Without it a declared installation's web-search request ends its cycle
    with [no_web_search_runner]. *)

val authorize_captured_exact_dispatch : store:Lane_addon_store.t -> declaration_id:string ->
  package_id:string -> configuration_revision:string ->
  (unit, Lane_addon_exact.dispatch_veto) result
(** On the existing Runtime owner, confirm a complete fresh enabled declaration,
    its semantic revision and the live configured incarnation before a new host
    Exact provider effect. [Declaration_replaced] when the fresh reading is
    complete, exactly one declaration has this id, it is enabled and of this
    package, exactly one entry that is not stopping holds a connection made
    from that declaration's file for the revision the file has now and runs
    the package the file names, and that revision is not
    [configuration_revision]. An entry holds its connection from the moment
    its worker is created. The guards that call this run in the host cycle of
    a worker that finished starting, and one installation has one entry at a
    time, so the entry found is the caller's own. Every other refusal is
    [Not_now]: a declaration that is off, unreadable or of another package,
    and a file that was edited while its worker is not attached yet.
    Inspect under the configuration serializer only;
    never reacquire the action serializer or hold either across provider work.
    The runner calls this again after admission/measurement yields and before
    each dispatch. Does not revalidate or discard a returned provider answer,
    and is never required for local retained-terminal recovery while Off.
    Raw source-byte revision is provenance, not this semantic authority. *)

val register_github_reader : Lane_addon_records.github -> unit
(** Server-owned GitHub access for [github_pulls] record grants, registered
    before configuration maintenance. Until then such a read waits as
    [source_unavailable]. *)

val answer_installation_question :
  config:Workspace.config -> declaration_id:string -> ask_id:string ->
  submissions:(string * Keeper_ask.response) list -> responder:Keeper_ask.responder ->
  (Keeper_ask.answer list, Lane_addon_asks.answer_failure) result
(** Records the operator's answer to an installation's question (RFC
    operator-quiz §4.6) and, when it is recorded, starts a host request cycle
    of the installation's live instance. A worker that is down receives the
    answer when it lists the question again. *)

val installation_questions :
  config:Workspace.config -> ((string * Lane_addon_asks.row list) list, string) result
(** Every declaration's questions, by declaration id, in the order asked. *)

val host_issue_to_json : Lane_addon_instance.host_issue -> Yojson.Safe.t
(** The [issue] of an instance's [host_requests] in the inspect payload. *)

val exact_runner : (Lane_addon_exact.runner * Lane_addon_exact.execution_authority) option ref

val web_search_runner :
  (access:Lane_addon_sources.access -> query:string -> limit:int option -> (Lane_addon_search_result.result, string) result) option ref

val host_status_json : Lane_addon_instance.host_status -> Yojson.Safe.t

val run_host_cycle :
  Lane_addon_instance.manager -> Lane_addon_instance.entry -> Lane_addon_instance.host_port ->
  unit
