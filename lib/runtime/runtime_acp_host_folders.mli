(** The folders made for one host: its workspace, Antigravity's configuration folder, and their removal. *)

val create_isolated_workspace
  :  sw:Eio.Switch.t
  -> ?prefix:string
  -> unit
  -> (string, Runtime_acp_error.error) result
(** Create a canonicalized, [0700], PID-tagged empty workspace directory bound
    to [sw] (removed automatically on switch release; a removal that fails is
    logged). Use as ACP [cwd] for [Native_none] / [Deny_all] turns so
    official CLIs that auto-allow reads inside [cwd] can never access
    workspace state or [.masc/]. *)

(** A folder made for one host that its removal left, and why. *)
type folder_left =
  { path : string
  ; detail : string
  }

val folder_left_to_string : folder_left -> string

(** The removal of every folder made for one host: [Error] lists, oldest
    first, the folders that stayed. *)
type host_folders = (unit, folder_left * folder_left list) result

(** What one host's process did, as {!start}'s [on_host_event] hears it. *)
type host_event =
  | Host_began  (** The fiber that spawns and reaps the child started. *)
  | Host_ended of host_folders
      (** That fiber ended: the child was reaped, or never spawned, and the
          folders made for the host were removed after it, with this
          result. *)

(** How a closed host ended. *)
type close_outcome =
  | Closed  (** The child was reaped and every folder made for the host removed. *)
  | Child_not_reaped
      (** The child was not reaped within the client's reap grace plus one
          second. It may still run and write in its folders, which stay
          until it is reaped. *)
  | Host_folders_left of folder_left * folder_left list
      (** The child was reaped, but these folders made for the host stayed. *)

val close_outcome_of_host_folders : (unit, folder_left * folder_left list) result -> close_outcome

type host_folders_removal =
  { folders : host_folders
  ; raised : (exn * Printexc.raw_backtrace) option
  }

val remove_host_folders : string list -> host_folders_removal

val raise_removal_exception : (exn * Printexc.raw_backtrace) option -> unit

val remove_host_folders_at_release : string list -> unit

val prepare_antigravity_gemini_dir : oauth_source:string option -> mcp_server:Runtime_acp_protocol.mcp_http_server option -> cwd:string -> native_posture:Runtime_native_tools.posture option -> (string * (string * string) option, Runtime_acp_error.error) result
