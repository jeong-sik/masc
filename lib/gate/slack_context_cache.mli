(** Slack_context_cache — bounded, thread-safe viewing-context cache populated
    from Slack's [app_context_changed] and [app_home_opened] events.

    Slack's [app_context_changed] may omit [user_id] on bot-token installs.
    Entries are keyed by [(app, team_id, Some user_id)] when a user id is
    known and [(app, team_id, None)] as the per-app/workspace fallback. Lookups
    check the user-scoped key first and fall back to [(app, team_id, None)].
    Updating with an empty entity list clears the target slot; capacity is
    bounded by LRU eviction rather than wall-clock expiry. *)

type t

val default_max_entries : int
(** Default capacity bound (1024 entries). *)

val create : ?max_entries:int -> unit -> t
(** Create an empty bounded cache. [max_entries] must be strictly positive
    (invalid values raise [Invalid_argument]). *)

val max_entries : t -> int
(** Configured capacity bound. *)

val length : t -> int
(** Current number of stored entries, exposed for diagnostics and tests. *)

val update :
  t ->
  app:Slack_app.t ->
  team_id:string option ->
  ?user_id:string ->
  Slack_gateway_state.app_context_entity list ->
  unit
(** Store [entities] for [(app, team_id, user_id)]. When [user_id] is omitted
    or blank, updates the [(app, team_id)] fallback slot. When [entities] is
    empty, removes that slot instead of storing an empty entry. *)

val lookup :
  t ->
  app:Slack_app.t ->
  team_id:string option ->
  user_id:string ->
  Slack_gateway_state.app_context_entity list
(** Resolve the cached viewing context for [(app, team_id, user_id)], checking
    the exact user key first and falling back to [(app, team_id, None)].
    Returns [[]] when no cached viewing context exists. *)

val clear : t -> unit
(** Drop every cached entry. *)
