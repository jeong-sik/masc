(** Keeper memory reads for the dashboard: the Librarian's working context, the
    Memory-OS facts with what happened to each, and the journal tail. *)

val memory_os_dashboard_json :
  config:Workspace.config -> keeper_id:string -> Yojson.Safe.t
(** The [memory_os] field of the [/turn-records] answer: the current snapshot's
    revision, update source, facts and last change, and the read error beside
    them when the snapshot cannot be read. *)

val handle_working_context_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/working-context] with the Librarian's
    context snapshot and its SHA-256, or [present: false] when the keeper has
    none. An invalid keeper name answers 400 and an unreadable snapshot 500. *)

val handle_facts_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/memory-facts] with
    {!Keeper_memory_facts.to_json}. An invalid keeper name answers 400. *)

val handle_journal_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/memory-journal] with
    {!Keeper_memory_journal.to_json} of the last [limit] lines, and their
    memory changes with [activity=1]. An invalid keeper name answers 400. A
    journal that {!Keeper_memory_journal.read} refuses answers 500 with
    [read_error]. *)

val handle_memory_os_internals_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/memory-os-internals] with
    {!Keeper_memory_internals.to_json}. An invalid keeper name answers 400. *)
