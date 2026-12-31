(** The workspace a command runs against, and the server that runs it: the
    options [--base-path], [--port] and [--host] with the order each is
    resolved in. A command takes these terms instead of declaring its own, so
    [masc init] run inside a workspace finds it the way [masc start] does. *)

open Cmdliner

val base_path : string Term.t
(** The root of the workspace ({!Workspace_root.resolve_current}), absolute and
    normalized: a folder that is there. The command refuses to run without one.
    The process works in it from then on ({!Workspace_root.adopt}), so
    in-process readers find it. *)

val chosen_base_path : (string, string) result Term.t
(** {!base_path} for a command that calls the accounts of the workspace or
    starts its clients. [Error] when only the current directory led to the
    workspace, with what to tell the person: the command says it in its own
    output format, and asks and starts nothing. *)

val unchosen_message : string -> string
(** What to tell the person of a workspace that only the current directory led
    to, given its root: how to select it. *)

val base_path_or_new : string Term.t
(** {!base_path}, but a named folder that is not there yet is taken too. For a
    command that makes the folder, or that setup asks before it is made. *)

val requested_base_path : string option Term.t
(** [--base-path] as it was typed. *)

type workspace_choice =
  | Named_by_operator  (** By [--base-path] or as the recorded default. *)
  | Current_directory_only
      (** Only the current directory led to it: a folder that holds
          [.masc/config], or no workspace at all. *)

val choice_of : Workspace_root.t -> workspace_choice
(** Who chose this workspace. The recorded default is the operator's choice
    also when the command runs inside it. *)

val requested_workspace_published : workspace_choice Term.t
(** For a command that can run without a workspace: when one is found, the
    process works in it. The answer says who chose the folder the command reads
    its settings from. *)

val selected_base_path : string option -> string option
(** The root {!base_path_or_new} would answer for this [--base-path]. *)

val port_argument : int option Term.t
(** [--port] as it was typed. *)

val port : int Term.t
(** {!port_argument}, resolved by {!resolve_connection_port}. *)

val resolve_connection_port
  :  string option
  -> int option
  -> (Workspace_connection.port, Workspace_connection.error) result
(** [resolve_connection_port requested_base_path port]
    ({!Workspace_connection.resolve}). *)

val resolved_port : int option Term.t -> int Term.t
(** A port option of another name or text, resolved as {!port} is. *)

val host_argument : string option Term.t
(** [--host] as it was typed. *)

val host : string Term.t
(** {!host_argument}, resolved as the server resolves the address it binds
    ({!Server_bootstrap_http.resolve_host}). *)

val resolved_host : string option Term.t -> string Term.t
(** A host option of another text, resolved as {!host} is. *)

val stdio_is_a_terminal : unit -> bool
(** Whether stdin and stdout are both a terminal. *)

val connection_cmd : int Cmd.t
(** [masc workspace-connection]. *)
