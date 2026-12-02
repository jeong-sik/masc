(** Account admission for a Keeper's runtime attempt. The walk supplies its
    principal and candidate. Runtime_account_access owns authorization. *)

val account_refused : Runtime_account_access.refusal -> Agent_core.Error.t
(** Translate an admission refusal to a non-rotating turn error. *)

val authorize :
  Runtime_account_access.request -> 'client Runtime_account_access.sealed ->
  ('client Runtime_account_access.authorized, Agent_core.Error.t) result

val authorize_host :
  Runtime_account_access.request ->
  Runtime_account_access.host_client ->
  (Runtime_account_access.host_account, Agent_core.Error.t) result

val authorize_api :
  Runtime_account_access.request -> Runtime_account_access.api_sealed ->
  (Llm_provider.Provider_config.t, Agent_core.Error.t) result

val with_call_slot :
  has_remaining_candidates:bool -> runtime:Runtime_instance.t ->
  on_busy:(Agent_core.Error.t -> 'a) -> (unit -> 'a) -> 'a
(** A walk with a fallback tries the account immediately. A final candidate in
    an Eio turn waits up to the Keeper lane admission budget. *)

val translate_api_result :
  sealed:Runtime_account_access.api_sealed -> provider:string ->
  ('a, Agent_core.Error.t) result -> ('a, Agent_core.Error.t) result
(** A personal key's HTTP 401 becomes a key refusal. *)
