(** Selecting a mode while creating a workspace. An existing workspace keeps its
    boot contract, including an [Off] recorded independently of config.json.
    A fresh request alone grants no account or host authority. *)

type workspace =
  | Single_user
  | Account_installation
  | Existing_authorization

type transport =
  | Http
  | Stdio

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

(** Check that [masc setup] can seed the host roster in an existing
    single-user workspace. This check never creates a workspace or writes its
    account mode. *)
val for_single_user_setup : base_path:string -> config_dir:string option -> (unit, string) result

(** Before the lease that establishes [.masc], HTTP creates the default mode
    for a new root. On a new root, stdio requires explicit single-user
    initialization and leaves workspace files untouched. Existing paths keep
    the complete boot judgment under the lease. *)
val before_server_start
  :  transport:transport
  -> base_path:string
  -> config_dir:string option
  -> (unit, string) result
