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
  source : Wire_runtime_config.runtime_edit_source;
  text : string;
}

type keeper_toml_draft = {
  found : string option;
  edited : string;
}
(** A Keeper file edited in [$EDITOR] and not saved yet. [found] is what the
    file held when the editor opened, [None] for no file. *)

type wiki_editor_draft = {
  endpoint : Http_client.endpoint;
  over : Wire_wiki.wiki_version;  (** The page the text was written over. *)
  text : string;
}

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
  account : Account_connection.t;
  stream_epoch : Epoch.t Atomic.t;
  owned_server : Masc_server_lifecycle.owned_server option Atomic.t;
  server_start_in_flight : bool Atomic.t;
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
  keeper_toml_drafts : (string * keeper_toml_draft) list Atomic.t;
      (** By the path of the file. *)
  wiki_editor_gen : int Atomic.t;
  wiki_editor_drafts : (string * wiki_editor_draft) list Atomic.t;
      (** Unsaved text, by page, workspace and credential. *)
  editor_active : bool Atomic.t;
  in_flight_gets : (Epoch.t * Cmd.get_request) Coalesced_reads.t;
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

val sender_is_current : t -> epoch:Epoch.t -> sender:Http_client.endpoint -> bool

val with_sender :
  t -> epoch:Epoch.t -> sender:Http_client.endpoint ->
  (Http_client.endpoint -> 'a) -> 'a option
(** Resume a suspended send only on its original connection and credential.
    A credential can change before the store receives the new identity. *)

val same_editor_workspace : Http_client.endpoint -> Http_client.endpoint -> bool
(** A saved draft may survive a reconnect to the same workspace and login. *)

val wiki_draft : t -> endpoint:Http_client.endpoint -> page:string -> wiki_editor_draft option
val keep_wiki_draft : t -> page:string -> wiki_editor_draft -> unit
val forget_wiki_draft : t -> endpoint:Http_client.endpoint -> page:string -> unit

val forget_saved_wiki_draft : t -> endpoint:Http_client.endpoint -> Wire_wiki.wiki_save -> unit
(** Forget only the submitted text over the submitted version. A later
    attempt can contain the same text over a different page version. *)

val fork_safe : t -> (unit -> unit) -> unit
