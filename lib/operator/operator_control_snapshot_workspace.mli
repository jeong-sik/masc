(** Operator dashboard workspace descriptor extracted from [Operator_control_snapshot]. *)

val workspace_json : Workspace.config -> Yojson.Safe.t
(** The workspace summary. A backlog that did not read, or that was read from
    its recovery copy, is named in the task fields. *)
