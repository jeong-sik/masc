(** The record every executor module works on, how it is made, and how it starts a fiber. *)

open Masc_tui_core
open Masc_tui_net
open Masc_tui_store
open Masc_tui_protocol
open Masc_tui_term

type editor_handoff = {
  pause_terminal : unit -> unit;
  resume_terminal : unit -> unit;
}

val noop_editor_handoff : editor_handoff

type runtime_editor_draft = {
  endpoint : Http_client.endpoint;
  source : Wire_runtime.runtime_edit_source;
  text : string;
}

type identity_discovery =
  | Awaiting_health
  | Account_identity of Rbac.auth_methods

type pending_editor =
  | Local_editor of (unit -> unit)
  | Music_editor of string option * (unit -> unit)

type t = {
  sw : Eio.Switch.t;
  closed : bool Atomic.t;
  io : Io_domain.t;
  worker : Worker_pool.t;
  clock : float Eio.Time.clock_ty Eio.Resource.t;
  cli : Cli_args.config;
  bus : Executor_bus.bus;
  endpoint_mu : Stdlib.Mutex.t;
  mutable account_credential : Local_operator_login.credential_source;
  mutable identity_discovery : identity_discovery;
  (** Protocol and login methods selected by health, protected by [endpoint_mu]. *)
  mutable identity_health_epoch : Epoch.t;
  endpoint : Http_client.endpoint Atomic.t;
  mutable planning_task_cache :
    (Epoch.t * Wire_tasks.task list Http_client.revalidation_slot) option;
  mutable planning_graphql_cache :
    (Epoch.t
    * (Wire_planning.planning_snapshot * Wire_planning.task_backlog_counts)
      Http_client.revalidation_slot)
    option;
  (** The endpoint mutex detaches this slot on an identity or workspace change.
      A read already in flight can finish only into the slot it captured. *)
  stream_epoch : Epoch.t Atomic.t;
  owned_server : Masc_server_lifecycle.owned_server option Atomic.t;
  active_memory_diagram_cancel : bool Atomic.t option Atomic.t;
  models_stream_stop : unit Eio.Promise.u option Atomic.t;
      (** Hangs up on the stream the Models screen follows. *)
  mcp_tools_list_in_flight : bool Atomic.t;
  skill_reads : Skill_reads.t;
  sse_hub : Sse_hub.t;
  voice_runner : Voice_runner.t;
  media_player : Media_player.t;
  in_tmux : bool;
  term_program : string option;
  editor_handoff : editor_handoff;
  music_theme : unit -> Theme.t * Color.depth;
  pending_editor : pending_editor option Atomic.t;
  pending_runtime_editor : (bool -> unit) option Atomic.t;
  runtime_editor_busy : bool Atomic.t;
  runtime_editor_draft : runtime_editor_draft option Atomic.t;
  wiki_editor_gen : int Atomic.t;
  editor_active : bool Atomic.t;
  in_flight_gets_mu : Stdlib.Mutex.t;
  in_flight_gets : (string, (Epoch.t * Cmd.get_request) option ref) Hashtbl.t;
  on_editor_ready : unit -> unit;
  on_quit : Exit_reason.t -> unit;
  on_restart : unit -> unit;
}

val create :
  sw:Eio.Switch.t ->
  io:Io_domain.t ->
  worker:Worker_pool.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  cli:Cli_args.config ->
  bus:Executor_bus.bus ->
  ?credential:Http_client.credential ->
  ?bearer_token:string option ->
  ?voice_backend:Voice_runner.backend ->
  ?in_tmux:bool ->
  ?term_program:string option ->
  ?editor_handoff:editor_handoff ->
  ?music_theme:(unit -> Masc_tui_core.Theme.t * Masc_tui_term.Color.depth) ->
  ?on_editor_ready:(unit -> unit) ->
  on_quit:(Exit_reason.t -> unit) ->
  on_restart:(unit -> unit) ->
  unit ->
  t

val current_endpoint : t -> Http_client.endpoint

val fork_safe : t -> (unit -> unit) -> unit
