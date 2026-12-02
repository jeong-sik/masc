(** What a health route says to a requester the server gives no read of its
    state: that this is a MASC server, its release version, and whether it is
    live and ready, with the startup phase. Nothing of the host, the
    workspace, the build or the process.

    The values here read no credential and no server state beyond the startup
    flags they are handed, so a caller cannot pass a workspace field into a
    public body by argument. *)

val server_field : string
(** ["server"]. *)

val server_name : string
(** ["masc"], the value of {!server_field} in every health body. *)

val version_field : string
(** ["version"]. *)

val auth_methods_field : string
(** ["auth_methods"]. *)

type auth_methods =
  { google : bool
  ; github : bool
  ; local_operator : bool
  ; dev_token : bool
  }

val auth_methods_to_json : auth_methods -> Yojson.Safe.t
(** [{"google": bool, "github": bool, "local_operator": bool, "dev_token": bool}]. *)

val default_auth_methods : auth_methods
(** Default public authentication discovery ([google = false; github = false;
    local_operator = false; dev_token = false]). *)

val health_json :
  ?auth_methods:auth_methods
  -> ready:bool
  -> phase:Server_startup_state.phase
  -> unit
  -> Yojson.Safe.t
(** [{server; version; account_mode; live; auth_methods; ready; phase}], seven
    keys and no other. [account_mode] is always ["Multi_account"]; [version] is
    [Build_version.current]; [live] is [Server_startup_state.is_live ()]. *)

val liveness_json : Yojson.Safe.t
(** [{live}]. *)

val readiness_json :
  ready:bool
  -> phase:Server_startup_state.phase
  -> step:Startup_progress.step
  -> Yojson.Safe.t
(** [{ready; phase}], and [step] while the server is not ready. [step] is one
    of the fixed words of {!Startup_progress.step_to_string}; it names where
    the boot is and nothing of the workspace. *)

val capabilities : string list
(** Additive server API capability flags advertised on [/api/v1/dashboard/shell]
    and authenticated [/health]. Never added to the unauthenticated public
    {!health_json} probe. *)

val capabilities_json : Yojson.Safe.t
(** JSON string array encoding of {!capabilities}. *)
