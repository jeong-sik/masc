(** Commits an instance: its observation, its saved record and its failures, and tells the observers what changed. *)

open Lane_addon_types

val install_observation_committed_observer :
  (base_path:string -> run_id:string -> installation_id:string -> instance_id:string ->
   seq:int -> output_ids:string list -> unit) -> unit
(** Install the one observer told when a declared installation commits an
    observation: the binding that names sequence [seq] of [instance_id] is
    written. It is called on the committing fiber after the write's mutex is
    released, so it must return quickly. [output_ids] are the package's
    declared outputs whose selected rows differ from the instance's
    observation before this one ({!Lane_addon_types.changed_outputs}). For the
    first observation of an instance they are the outputs that select rows,
    without those whose rows are the ones its installation observed last. All
    of them are named when the installation has no earlier observation, when
    its declaration or package changed since, and when that observation cannot
    be read. An observation that changed no output is not announced. An
    instance attached with no declaration is not announced, and a commit whose
    fiber is cancelled in the write is not announced either. *)

type binding_writer = store:Lane_addon_store.t -> instance_id:string -> Yojson.Safe.t ->
  (unit, Lane_addon_store.binding_write_error) result

val binding_writer_key : binding_writer Eio.Fiber.key

val notify_change : Lane_addon_instance.manager -> unit

val notify_retained :
  Lane_addon_instance.manager -> instance_id:string -> (string * Yojson.Safe.t) list -> unit

val persist :
  ?attaching:bool -> Lane_addon_instance.manager -> Lane_addon_instance.entry ->
  (unit, string) result

val failed :
  ?refresh_dependents:bool -> Lane_addon_instance.manager -> Lane_addon_instance.entry ->
  Lane_addon_lifecycle.failure -> unit

val outcome_unknown : Lane_addon_instance.manager -> Lane_addon_instance.entry -> string -> unit

val await_settled : Lane_addon_instance.entry -> (unit, string) result

val fork_isolated : sw:Eio.Switch.t -> (unit -> unit) -> unit

val release_detached : Lane_addon_instance.manager -> Lane_addon_instance.entry -> unit

val publish_resource :
  Lane_addon_resource_events.lifecycle -> Lane_addon_instance.entry ->
  Lane_addon_lifecycle.resource option -> string option -> unit

type observation_writer = store:Lane_addon_store.t -> instance_id:string -> seq:int ->
  sources:Yojson.Safe.t -> output -> (unit, Lane_addon_store.observation_write_error) result

val observation_writer_key : observation_writer Eio.Fiber.key

val commit_output :
  ?refresh_dependents:bool -> Lane_addon_instance.manager -> Lane_addon_instance.entry ->
  sources:Yojson.Safe.t -> Lane_addon_types.output -> (unit, string) result
