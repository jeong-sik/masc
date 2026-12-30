(** Command facts carried in producer metadata. The tool disposition says
    whether a reply was delivered. It cannot supply the child's status. *)
type t =
  | Started of string
      (** A background request was accepted under this receipt id. *)
  | Process of Unix.process_status
  | Timed_out of Keeper_tool_execute_input.timeout_budget
  | Unknown
      (** A command has no unambiguous observation. No exit is inferred. *)

val of_completion :
  completion:Masc_exec.Exec_dispatch.completion ->
  timeout_budget:Keeper_tool_execute_input.timeout_budget -> t

val timeout_fields : Keeper_tool_execute_input.timeout_budget -> (string * Yojson.Safe.t) list
(** The limit and its source, shared by the model payload and the log. *)

val to_json : t -> Yojson.Safe.t
(** Only the status, deadline, or receipt address. No command or output. *)

val evidence_field : t -> string * Yojson.Safe.t

val of_evidence : tool:string -> Yojson.Safe.t option -> t option
(** [None] for tools outside the Execute handler. For an Execute call,
    missing or unreadable evidence gives [Some Unknown]. The model text,
    including a potentially truncated output, is never read. *)
