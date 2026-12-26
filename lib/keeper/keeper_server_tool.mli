(** The Tools whose work is on what the Keepers of a workspace share: the
    Board, Tasks, Goals, schedules, the constitution, Skills, the browser, the
    machines, the other Keepers. The server runs them. It holds those stores
    in memory, tells their readers of a change, and is their one writer.

    A Keeper in a process of its own asks the server for the call instead
    ({!ask_the_server}). *)

type t
(** One such Tool. *)

val of_descriptor : Keeper_tool_descriptor.t -> t option
(** [None]: the Tool runs where the Keeper runs, on the Keeper's own files,
    its sandbox, or a service outside masc. *)

(** What a call says beside its arguments. *)
type call =
  { continuation_channel : Keeper_continuation_channel.t option
  ; turn_ref : Ids.Turn_ref.t option
  ; result_projection : Tool_output.model_projection
  ; gate_context : (unit -> Keeper_gate.causal_context) option
  ; gate_grant : Keeper_gate.cycle_grant option
  }

(** What the process that runs the Tool gives it. *)
type resources =
  { sw : Eio.Switch.t option
  ; clock : float Eio.Time.clock_ty Eio.Resource.t option
  ; proc_mgr : Eio_unix.Process.mgr_ty Eio.Resource.t option
  ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t option
  ; publication_recovery_provider : Keeper_publication_recovery_availability.provider
  ; turn_sandbox_factory : Keeper_sandbox_factory.t option
      (** The running turn's. Without it a Tool that reads the Keeper's files
          reads them as the Keeper's own settings say. *)
  }

val run :
  resources ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  call ->
  t ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** Runs it in this process. *)

val passes_a_gate : t -> bool
(** Whether the Tool can ask for an approval, so that it needs the call's
    [gate_context] and [gate_grant]. *)

val name : t -> string

val id : t -> string
(** Its descriptor's. *)

val find : string -> t option
(** By {!id}. *)

type ask =
  invocation:Agent_core.Tool_contract.Invocation.t option ->
  call ->
  t ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** [invocation] is the one whose whole work this call is. *)

val ask_the_server : Agent_core.Tool.recorder -> ask -> unit
(** From here on {!handle} asks this function. Said once, before the first
    turn, by a process that does not hold the shared stores. The server records
    each call by its [invocation], and the recorder says when that record may
    go. *)

val recorder : Keeper_tool_descriptor.t -> Agent_core.Tool.recorder option
(** Of a Tool that a server records: the next process may ask again for a call
    that this one left without an answer. Nothing of the call happens here
    beside asking, so nothing happens twice. *)

val handle :
  invocation:Agent_core.Tool_contract.Invocation.t option ->
  resources ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  call ->
  t ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** What a turn calls: {!run}, or the function given to {!ask_the_server}. *)
