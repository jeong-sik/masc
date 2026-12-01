type workspace = private
  { base_path : Keeper_registry_types.Registry_base_path.t
  ; input_base_path : string
  }

val workspace_of_input : string -> workspace

val install : (base_path:string -> keeper_name:string -> unit) -> unit
val install_scoped : (workspace:workspace -> keeper_name:string -> unit) -> unit

val changed : base_path:string -> keeper_name:string -> unit
(** Nonblocking notification after a queue commit or a finished turn. The
    installed callback only submits a latest-wins working-context pass; it
    must not read or mutate queues. *)

val changed_for_entry : Keeper_registry_types.registry_entry -> unit
(** Notify for the Keeper entry already selected by the queue commit. *)
