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

type temporary_home
(** A home made for one host only, bound to the folder identities observed
    before starting its client. A retained home cannot be passed as one. *)

val create_temporary_home
  :  sw:Eio.Switch.t
  -> prefix:string
  -> (temporary_home, Runtime_acp_error.error) result

val home_path : temporary_home -> string

(** A folder made for one host that its removal left, and why. *)
type folder_left =
  { path : string
  ; detail : string
  }

val folder_left_to_string : folder_left -> string

(** The removal of every folder made for one host: [Error] lists, oldest
    first, the folders that stayed. *)
type host_folders = (unit, folder_left * folder_left list) result

(** What one host's process did, as {!Runtime_acp_client.start}'s [on_host_event] hears it. *)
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

val close_outcome_of_host_folders :
  (unit, folder_left * folder_left list) result -> close_outcome

type host_folders_removal =
  { folders : host_folders
  ; raised : (exn * Printexc.raw_backtrace) option
  }

val remove_host_folders : ?home:temporary_home -> string list -> host_folders_removal
(** After reaping the child, also retire its temporary home, including any
    read-only package directories. Ordinary paths keep their permissions. *)

val raise_removal_exception : (exn * Printexc.raw_backtrace) option -> unit

val remove_host_folders_at_release : string list -> unit

(** The [--gemini-dir] of one Antigravity host: a folder made for it, or its
    Keeper's own, whose conversations a later host resumes. *)
type gemini_dir =
  | Made_gemini_dir of string
  | Kept_gemini_dir of Runtime_antigravity_kept_dir.t

val gemini_dir_path : gemini_dir -> string

val with_gemini_dir_leftovers : gemini_dir option -> (string list -> 'a) -> 'a
(** Calls the function once with the paths that go with the host: a made
    folder, or what a kept one holds besides its conversations. *)

val prepare_antigravity_gemini_dir :
  kept_dir:string option -> oauth_source:string option ->
  mcp_server:Runtime_acp_protocol.mcp_http_server option ->
  cwd:string -> native_posture:Runtime_native_tools.posture option ->
  (gemini_dir * (string * string) option, Runtime_acp_error.error) result
(** Writes the host's settings into [kept_dir], the Keeper's own folder, or
    into a folder made for the host when there is none. The second value names
    MASC's MCP server and the folder of its tool schemas. *)
