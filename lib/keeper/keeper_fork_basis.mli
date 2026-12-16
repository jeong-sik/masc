(** Stable evidence for sibling thoughts. Execution progress has a
    separate clock, used by the Librarian and station receipts. *)
val capture :
  config:Workspace.config -> Keeper_fork.input -> string option
(** Requires one live owner and its declared task. Includes the actual
    task and its linked Goals when assigned. Missing authority, a missing
    task or an unreadable source yields no evidence of currency. *)
