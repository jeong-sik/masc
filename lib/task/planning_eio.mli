(** Durable current Task selection for one canonical workspace actor. *)

val get_current_task : Workspace_core.config -> agent_name:string -> string option
(** [None] means the actor has no stored selection. *)

val set_current_task
  : Workspace_core.config -> agent_name:string -> task_id:string -> (unit, string) result
(** Persist the actor's selection. An error means the directory could not be
    created or quarantined, or the write failed. *)

val clear_current_task : Workspace_core.config -> agent_name:string -> unit
(** Remove this actor's persisted selection. *)

val current_task_file : Workspace_core.config -> agent_name:string -> string
(** Path of the actor's marker under the workspace selection directory. *)

val with_pointer_lock : string -> (unit -> 'a) -> 'a
(** Serialize [f] against in-process writers and sweepers operating on the same
    canonical current-task pointer path across Eio fibers and OS systhreads
    using a bounded striped {!Cross_context_mutex} table, creating no lock
    files on disk. *)

val trash_dirname : string
(** The directory quarantined task files go to below [<base>/.masc]. *)
