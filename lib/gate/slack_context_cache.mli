(** Slack_context_cache — bounded, thread-safe viewing-context cache populated
    from Slack's [app_context_changed] and [app_home_opened] events.

    The gateway admits the owner before writing. Each entry belongs to one
    Keeper app and one exact Slack account. A missing workspace or a blank
    workspace or user id never identifies an entry. Capacity is bounded by
    LRU eviction. *)

type t

val create : max_entries:int -> unit -> t
(** Create an empty bounded cache. [max_entries] must be strictly positive
    (invalid values raise [Invalid_argument]); the server passes
    [slack_caches.context_max_entries] from runtime.toml. *)

val max_entries : t -> int
(** Configured capacity bound. *)

val length : t -> int
(** Current number of stored entries, exposed for diagnostics and tests. *)

val update :
  t ->
  keeper_name:string ->
  team_id:string option ->
  user_id:string ->
  Slack_gateway_state.app_context_entity list ->
  unit
(** Store [entities] for [(keeper_name, team_id, user_id)]. An empty list
    clears only that entry. *)

val lookup :
  t ->
  keeper_name:string ->
  team_id:string option ->
  user_id:string ->
  Slack_gateway_state.app_context_entity list
(** Return only the exact account's viewing context, or [[]] when absent. *)

val clear : t -> unit
(** Drop every cached entry. *)
