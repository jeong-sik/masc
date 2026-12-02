(** Selecting a mode while creating a workspace. An existing workspace keeps its
    boot contract, including an [Off] recorded independently of config.json.
    A fresh request alone grants no account or host authority. *)

type workspace =
  | Single_user
  | Account_installation
  | Existing_authorization

(** [prepare] creates the initial mode only when [.masc] is absent and the
    installation record is absent. It publishes the directory and the mode
    together, without replacing a directory another initializer created.
    [single_user] is an explicit first-install choice. An existing account
    installation cannot be downgraded this way. Existing authorization files
    are never opened for writing. *)
val prepare
  :  base_path:string
  -> config_dir:string option
  -> single_user:bool
  -> (workspace, string) result

(** Before a server acquires the lease that establishes [.masc], create the
    default request only for a new root. Existing paths keep the complete
    boot judgment under that lease. *)
val before_server_start : base_path:string -> config_dir:string option -> (unit, string) result
