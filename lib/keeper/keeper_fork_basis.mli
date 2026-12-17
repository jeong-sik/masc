(** Stable evidence for sibling thoughts. Execution progress has a
    separate clock, used by the Librarian and station receipts. *)
val capture :
  config:Workspace.config -> Keeper_fork.input -> string option
(** Requires one live owner and its declared task. Includes the actual
    active task and its linked Goals from one fenced read. Missing authority,
    lease contention and ambiguous identities yield no evidence of currency. *)
