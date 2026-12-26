(** Where a Keeper's process and the server keep what they share, one directory
    for each Keeper under the workspace's state. *)

val lease : base_path:string -> keeper_name:string -> string
(** The file whose kernel lock the process holds ({!Keeper_process_lease}). *)

val socket : base_path:string -> keeper_name:string -> string
(** Where the process listens. It is among the workspace's own files, which no
    system cleans up. *)

val output : base_path:string -> keeper_name:string -> string
(** What the process that runs now writes to its standard output and error. *)

val previous_output : base_path:string -> keeper_name:string -> string
(** The same of the process before it. *)

val calls : base_path:string -> keeper_name:string -> string
(** The directory of {!Server_keeper_process_calls}. *)

val loans : base_path:string -> keeper_name:string -> string
(** The directory of {!Server_keeper_lending_record}. *)

val prepare : base_path:string -> keeper_name:string -> unit
(** Make the directories. *)

val keepers : base_path:string -> string list
(** The Keepers that have had a process here. *)
