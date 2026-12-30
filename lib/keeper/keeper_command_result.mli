(** Command facts carried in producer metadata. The tool disposition describes
    the handler's work. It cannot supply the child's status. *)
type t =
  | Started of string
      (** A background request was accepted under this receipt id. *)
  | Process of Unix.process_status
  | Timed_out of Keeper_tool_execute_input.timeout_budget
  | Effect_unknown
      (** A dispatch failed after the request could have reached the endpoint.
          Check for effects before considering another attempt. *)
  | Unknown
      (** A command has no unambiguous observation. No exit is inferred. *)

val observed : t option -> t option
(** Retain only producer observations. [Unknown] alone, including on a
    request rejected before dispatch, establishes no command activity. *)

val of_completion :
  completion:Masc_exec.Exec_dispatch.completion ->
  timeout_budget:Keeper_tool_execute_input.timeout_budget -> t

val timeout_fields : Keeper_tool_execute_input.timeout_budget -> (string * Yojson.Safe.t) list
(** The limit and its source, shared by the model payload and the log. *)

val to_json : t -> Yojson.Safe.t
(** Only the status, deadline, or receipt address. No command or output. *)

val key : string
(** The optional observation's field name for closed history records. *)

val evidence_field : t -> string * Yojson.Safe.t

val is_command : string -> bool
(** Public and internal names of the registered Execute handler. *)

val split : tool:string -> Yojson.Safe.t option -> (string * Yojson.Safe.t) option * Yojson.Safe.t option
(** Lift the command observation into the ledger row before bounding the
    diagnostic payload. There is only one copy of the observation. *)

val of_evidence : tool:string -> Yojson.Safe.t option -> t option
(** Accept producer evidence or the recorded row. [None] for other tools.
    Missing or unreadable command evidence gives [Some Unknown]. The model text,
    including a potentially truncated output, is never read. *)
