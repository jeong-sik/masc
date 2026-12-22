(** Which accounts of a configuration are at fault ({!Runtime_account_fault}),
    and which of the faults a save would add. *)

val faults :
  Runtime_instance.t list -> (Runtime_schema.provider * Runtime_account_fault.t) list
(** Each account at fault once, in the order its runtimes come in. *)

val added :
  on_disk:Runtime_schema.provider list ->
  (Runtime_schema.provider * Runtime_account_fault.t) list ->
  (Runtime_schema.provider * Runtime_account_fault.t) list
(** The faults the file on disk does not have: those of an account it does not
    declare, and those of one whose key, home or address it writes another way.
    A key file that went away since the last save is not here, so every other
    save still goes through. *)
