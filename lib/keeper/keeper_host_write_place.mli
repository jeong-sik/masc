(** Who writes a file of this host, and where.

    Every write of a tree on this host starts with {!at}: it resolves the path
    of the call, takes the lease of the file, and turns what the write answers
    into the result of the tool. *)

type caller =
  { config : Workspace.config
  ; meta : Keeper_meta_contract.keeper_meta
  ; turn_sandbox_factory : Keeper_sandbox_factory.t option
  ; publication_recovery : Keeper_publication_recovery_availability.turn_context
  ; continuation_channel : Keeper_continuation_channel.t option
  ; gate_context : (unit -> Keeper_gate.causal_context) option
  ; gate_grant : Keeper_gate.cycle_grant option
  }
(** The Keeper that makes the call, and what the Gate reads about the turn. *)

type t = private
  { caller : caller
  ; confined : Keeper_alerting_path.confined_path
  ; target : string  (** the path on this host: the lease, the Gate and the log *)
  ; shown : string  (** the path the Keeper knows the file by *)
  }

val at :
  caller ->
  endpoint:Keeper_alerting_path.confined_path_endpoint ->
  raw_path:string ->
  (t -> (Keeper_tool_filesystem_runtime_write_types.file_write_attempt, string) result) ->
  Keeper_tool_execution.t
(** Run a write at [raw_path] while no other write of that file runs. The write
    does not start when the path is refused, when the client withdrew the call
    while it waited, or when the path lies outside the turn's sandbox. *)

val keeper_name : t -> string

val error_payload : t -> string -> string
(** An error of this file, with the path the Keeper knows. *)

val via_fields : t -> (string * Yojson.Safe.t) list
(** The field that says the call ran in a sandbox; empty when it did not. *)

val parent_scope :
  parent_dir:_ Eio.Path.t ->
  parent_components:string list ->
  missing_parents:string list ->
  (Keeper_alerting_path.path_effect_parent_scope, string) result
(** The directory that a write changes, as the Gate is told about it. *)

val projected :
  ('a, Keeper_alerting_path.path_effect_projection_error) result -> ('a, string) result
