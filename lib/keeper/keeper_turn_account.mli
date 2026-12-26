(** Account admission for a Keeper's runtime attempt. The walk supplies its
    principal and candidate. Runtime_account_access owns authorization. *)

val account_refused : Runtime_account_access.refusal -> Agent_core.Error.t
(** Translate an admission refusal to a non-rotating turn error. An account
    that gave nothing to start a client with is the one refusal the walk goes
    past: it is the error of an API account whose key is unavailable. *)

val authorize :
  ?grant:Runtime_account_access.grant ->
  Runtime_account_access.request -> 'client Runtime_account_access.sealed ->
  ('client Runtime_account_access.authorized, Agent_core.Error.t) result

val authorize_host :
  Runtime_account_access.request ->
  Runtime_account_access.host_client ->
  (Runtime_account_access.host_account, Agent_core.Error.t) result

val authorize_api :
  ?grant:Runtime_account_access.grant ->
  Runtime_account_access.request -> Runtime_account_access.api_sealed ->
  (Llm_provider.Provider_config.t, Agent_core.Error.t) result

val with_call_slot :
  request:Runtime_account_access.request ->
  has_remaining_candidates:bool -> runtime:Runtime_instance.t ->
  on_busy:(Agent_core.Error.t -> 'a) ->
  (Runtime_account_access.grant option -> 'a) -> 'a
(** Run it in a call of the runtime's account, with the grant a borrowed call
    brought. A walk with a fallback tries the account immediately. A final candidate in
    an Eio turn waits up to the Keeper lane admission budget. [on_busy] also
    gets the refusal of a server that does not lend [request] the account. *)

val with_account_seat :
  has_remaining_candidates:bool -> runtime:Runtime_instance.t ->
  on_busy:(Agent_core.Error.t -> 'a) -> (unit -> 'a) -> 'a
(** Run [f] holding a seat of the runtime's account, the seat an exact lane's
    client takes ({!Exact_lane_slots.account_scheduler}). A runtime with no
    published seats runs at once. A walk with a fallback takes a free seat or
    gives [on_busy]. A final candidate waits at [Standard], in arrival order
    with the standalone verdicts, for as long as a Keeper turn waits for its
    call slot, then gives [on_busy]. *)

val translate_api_result :
  sealed:Runtime_account_access.api_sealed -> provider:string ->
  ('a, Agent_core.Error.t) result -> ('a, Agent_core.Error.t) result
(** A personal key's HTTP 401 becomes a key refusal. *)
