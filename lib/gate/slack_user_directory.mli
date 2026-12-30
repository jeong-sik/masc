(** An app's checked [users.info] profiles. A writer's workspace and bot
    classification use the profile for the requested ID. Display labels
    are only for rendering and never identify a writer. *)

type t

type cache_capacity =
  | Unbounded
  | Max_entries of int
(** Declared cache capacity bound. [Max_entries n] requires [n > 0] (invalid
    values raise [Invalid_argument]). Expired entries are always pruned before
    evicting the least-recently-used live entry. *)

type config =
  { success_ttl_sec : float
  ; failure_ttl_sec : float
  ; capacity : cache_capacity
  }

type profile_result = (Slack_rest_client.user_info_ok, Slack_rest_client.error) result

type lookup_error =
  | Different_user  (** Slack answered for someone else. No authority follows. *)
  | Lookup_failed of Slack_rest_client.error

type lookup_result = (Slack_rest_client.user_info_ok, lookup_error) result

val create :
  success_ttl_sec:float ->
  failure_ttl_sec:float ->
  ?capacity:cache_capacity ->
  ?sw:Eio.Switch.t ->
  ?on_display_miss:((unit -> lookup_result) -> lookup_result option) ->
  fetch:(user_id:string -> profile_result) ->
  now:(unit -> float) ->
  unit ->
  t
(** [success_ttl_sec] is how long a [users.info] answer serves from cache;
    [failure_ttl_sec] is how long a failed one is kept, so {!display_label}
    and {!render_text} do not fetch a permanently failing id (e.g. missing
    [users:read] scope) on every inbound message. {!user_info} asks again at
    once. The server passes both from [slack_caches] in runtime.toml. [fetch] and [now] are injected so cache behavior is
    deterministic under test; production passes
    {!Slack_rest_client.users_info} and [Unix.gettimeofday].
    [sw] is the receiving app's switch. If supplied, late and overlapping
    reads of the same account share one request and one checked cache
    update. Without a switch the caller owns the read.
    [on_display_miss] may skip or stop waiting for a label. Cached names
    and mandatory {!user_info} reads bypass it. *)

val create_with_config :
  config:config ->
  ?sw:Eio.Switch.t ->
  ?on_display_miss:((unit -> lookup_result) -> lookup_result option) ->
  fetch:(user_id:string -> profile_result) ->
  now:(unit -> float) ->
  unit ->
  t
(** Same as {!create} configured from an explicit {!config} record. *)

val config : t -> config
(** Resolved cache configuration. *)

val checked_profile :
  user_id:string -> profile_result -> lookup_result
(** Bind a [users.info] reply to the requested user before keeping it for
    display, a writer's workspace or a bot classification. *)

val user_info_for_display :
  t -> user_id:string -> profile_result option
(** Like {!display_label}, but keeps the profile so a caller can check the
    account and workspace before using a name. [Some (Error _)] reports a
    fresh lookup failure once. A skipped read, an empty ID, a different account and a
    failure still inside the display failure TTL return [None]. *)

type display = { workspace : string option; label : string option }

val display_of_profile :
  team_id:string option -> user_id:string -> Slack_rest_client.user_info_ok option -> display
(** Resolve a display profile against an optional writer workspace.
    An unknown or mismatched account cannot supply a label for a known
    sender. A mention without a workspace can only learn it from the
    matching profile. Only for rendering, never to admit a writer. *)

val display_label : ?team_id:string -> t -> user_id:string -> string option
(** The user's display label by Slack's documented precedence
    ([profile.display_name], then [profile.real_name], then the legacy
    handle). [None] when the lookup failed or no name is usable — callers
    render the raw id. Serves from cache within the TTLs; fetches otherwise. *)

val user_info : t -> user_id:string -> lookup_result
(** The matching [users.info] profile from the same cache. A failure,
    including a response for a different user, is returned to the caller.
    The next call asks Slack again even inside the display failure TTL. *)

(** Who the bot's own mention stands for in one message: the connector-wide
    rule of {!Connector_self_mention}. [Bot_user_id_unknown] is the case where
    [auth.test] gave no bot user id; every mention then renders through the
    directory. *)
type self = Connector_self_mention.t =
  | Bot_user_id_unknown
  | Bound_keeper of { bot_user_id : string; keeper_name : string }

val mention_name :
  self:self ->
  known_keeper_of_bot:(string -> string option) ->
  remembered:(team_id:string option -> user_id:string -> string option -> string option) ->
  t option ->
  user_id:string -> label:string option -> string option
(** The name {!render_text} writes for a mention of [user_id] that Slack
    labelled [label]; [None] when the mention keeps its wire form. *)

val render_text :
  t option ->
  self:self ->
  ?known_keeper_of_bot:(string -> string option) ->
  ?remembered:(team_id:string option -> user_id:string -> string option -> string option) ->
  ?usergroup:(usergroup_id:string -> string option) ->
  channel:(channel_id:string -> string option) ->
  string ->
  string
(** Slack wire text as a person reads it ({!Slack_wire_text.render}), with
    user mentions named here and a channel mention without Slack's label
    named by [channel]. A mention whose id equals [self]'s
    [bot_user_id] renders as [@keeper_name], then [known_keeper_of_bot] maps
    other open Keeper apps' bots to their Keeper names (RFC
    a-keeper-has-its-own-slack-app §3.4), before falling back to Slack's
    supplied label or [users.info]. Without a directory [users.info] is not
    asked. [remembered] is given the workspace and label of the mentioned
    user, both absent when no profile identified the account. [usergroup]
    names a group mention Slack left unlabelled. A mention whose id cannot be
    resolved keeps its wire form. *)

val label_of_user_info : Slack_rest_client.user_info_ok -> string option
(** Display precedence over one [users.info] record, exposed for unit
    tests. *)
