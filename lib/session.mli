(** Session -- Agent session registry with rate limiting.

    Tracks connected agents, enforces per-category rate limits,
    manages notification queues, and provides MCP session-id
    lifecycle (create, get, cleanup). *)

open Masc_domain

module AgentMap : Map.S with type key = String.t

(** {1 Session Types} *)

(** Session info stored in the registry. *)
type session = {
  agent_name: string;
  connected_at: float;
  last_activity: float;
  is_listening: bool;
  message_queue: Yojson.Safe.t Eio.Stream.t;
}

(** Rate-limit tracking per category. *)
type rate_tracker = {
  general_timestamps: float list;
  broadcast_timestamps: float list;
  task_ops_timestamps: float list;
  burst_used: int;
  last_burst_reset: float;
}

(** Session registry managing all connected agents. *)
type registry

(** Raised when a registry operation is still queued, or an unclaimed restore
    is in discovery, while its actor switch is released. This is distinct from
    cooperative Eio cancellation. *)
exception Registry_closed

(** {1 Registry Lifecycle} *)

(** Create a new session registry with optional rate-limit config. *)
val create : ?config:rate_limit_config -> unit -> registry

(** Start the Actor state loop for the registry. *)
val start_loop : registry -> sw:Eio.Switch.t -> unit

(** {1 Agent Sessions} *)

(** Register a new agent session (or replace if name exists). *)
val register : registry -> agent_name:string -> session

(** Unregister an agent session. When processed, this also retires its name
    from every currently admitted restore, even if no session currently exists.
    A fresh restore admitted afterward may restore the persisted name again. *)
val unregister : registry -> agent_name:string -> unit

(** Update the activity timestamp and optionally the listening flag. *)
val update_activity :
  registry -> agent_name:string -> ?is_listening:bool -> unit -> unit

(** Get session *)
val get_session : registry -> agent_name:string -> session option

(** {1 Rate Limiting} *)

(** Create an empty rate tracker. *)
val create_tracker : float -> rate_tracker

(** Get timestamps for a given rate-limit category. *)
val get_timestamps : rate_tracker -> rate_limit_category -> float list

(** Set timestamps for a given rate-limit category. *)
val set_timestamps : rate_tracker -> rate_limit_category -> float list -> rate_tracker

(** Check rate limit for an agent (simple, uses GeneralLimit + Worker). *)
val check_rate_limit :
  registry -> agent_name:string -> bool * int

(** Check rate limit with explicit category and role.
    Returns [(allowed, wait_seconds)]. *)
val check_rate_limit_ex :
  registry -> agent_name:string ->
  category:rate_limit_category -> role:agent_role ->
  bool * int

(** Return rate-limit status as JSON for an agent. *)
val get_rate_limit_status :
  registry -> agent_name:string -> role:agent_role -> Yojson.Safe.t

(** {1 Message Queue} *)

(** Max notification queue size per session. *)
val max_notification_queue : int

(** Push once per matching session, excluding the sender. The primary
    mention stays on the message. Additional names select exact session
    keys, independent of the Keeper alias resolver. No names selects all
    peers. Returns the target agent names that received the message. *)
val push_message :
  ?request_id:string -> ?context_mentions:string list ->
  registry -> from_agent:string -> content:string ->
  mention:string option -> string list

(** Push a system notification to all active sessions.
    Does not exclude the sender and has no mention filter. *)
val push_notification_to_active_agents :
  registry -> event:Yojson.Safe.t -> int

(** Pop the next message from an agent's queue, if any. *)
val pop_message : registry -> agent_name:string -> Yojson.Safe.t option

(** {1 Status & Diagnostics} *)

(** Return all agent statuses as JSON objects. *)
val get_agent_statuses : registry -> Yojson.Safe.t list

(** Formatted multi-line status string for display. *)
val status_string : registry -> string

(** List of currently connected agent names. *)
val connected_agents : registry -> string list

(** Restore missing agent sessions from names in the actual owner directory.
    Host existence/directory checks and name discovery run in the common I/O
    executor before dispatch, outside the registry state mutex. The actor (or
    existing direct fallback) creates queues and merges into its current state.
    Existing sessions retain their queue, timestamps and listening state.

    Matching [.json] entry names, directory/symlink handling and missing/non-
    directory no-op behavior are unchanged; file contents are not read. A host
    discovery error reaches the caller before any restore message is queued.
    Entry/completion cancellation checks prevent a cancelled discovery from
    dispatching. Each admitted restore retains names unregistered while it is
    open and omits them when the owner applies its discovered names. This includes
    an absent name registered and removed during discovery. The bookkeeping is
    released on success, failure or cancellation; no permanent tombstone or
    clock/count expiry is used. A later fresh restore may restore that name.

    The owner claims the restore scope before applying it. Caller cancellation
    before that claim can invalidate even an already queued restore; after the
    claim it does not undo publication. Actor-switch release invalidates all
    unclaimed scopes, including discoveries whose callers outlive the actor, so
    their late results cannot apply after restart. Neither mechanism forcibly
    stops host I/O. Non-Eio callers discover inline. This restores agent-name
    presence, separately from MCP transport-session authority. *)
val restore_from_disk : registry -> agents_path:string -> unit

module For_testing : sig
  (** The same real directory discovery, scope and owner-publication protocol.
      Runs [after_discovery] on the caller after host discovery, before the
      completion cancellation check and owner dispatch. The callback only orders
      actual registration/removal, cancellation and actor-lifetime scenarios;
      it does not replace storage or expose registry/scope internals. *)
  val restore_from_disk :
    after_discovery:(unit -> unit) -> registry -> agents_path:string -> unit
end

(** {1 MCP Session Store} *)

(** MCP session-id management (separate from agent sessions). *)
module McpSessionStore : sig

  (** An MCP session record. *)
  type mcp_session = {
    id: string;
    created_at: float;
    last_activity: float;
    agent_name: string option;
    metadata: (string * string) list;
    request_count: int;
  }

  (** Start the Actor state loop for the store. *)
  val start_loop : sw:Eio.Switch.t -> unit

  (** Generate a cryptographically random MCP session ID. *)
  val generate_id : unit -> string

  (** Create and store a new MCP session. *)
  val create : ?agent_name:string -> unit -> mcp_session

  (** Look up an MCP session by ID (updates activity). *)
  val get : string -> mcp_session option

  (** Look up an MCP session by ID without updating activity or request
      count.  Used by validation paths that should not refresh the session
      expiry window. *)
  val peek : string -> mcp_session option

  (** Return an existing session by [id], or create one if missing.
      Does not update activity when returning an existing session. *)
  val get_or_create : id:string -> ?agent_name:string -> unit -> mcp_session

  (** Synchronize a backing SSE session with an active transport session:
      creates [id] when absent, or refreshes [last_activity] (monotonic max)
      and fills an unbound [agent_name] when present. *)
  val sync_transport_session :
    id:string -> ?agent_name:string -> last_activity:float -> unit -> mcp_session

  (** Serialize an MCP session to JSON. *)
  val to_json : mcp_session -> Yojson.Safe.t

  (** List all active MCP sessions. *)
  val list_all : unit -> mcp_session list

  (** Remove an MCP session by ID.  Returns [true] if found. *)
  val remove : string -> bool
end

(** Start a background fiber that cleans up stale MCP sessions once every
    tenth of [session.max_age_sec], read before each pass.  Call once at
    server startup. *)
val start_mcp_session_cleanup_loop :
  sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> unit -> unit
