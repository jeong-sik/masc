(** File and lease identities shared by Goal and Task writers. *)
val goals_filename : string
val goals_path : Workspace_utils.config -> string
val goal_task_links_lock_path : Workspace_utils.config -> string
val backlog_lock_path : Workspace_utils.config -> string

(** Revalidate the caller's held leases in Goal, backlog, index order.
    Acquire all required leases before entering. The callback may write
    under these fences and must not reacquire them. An [Error] means the
    callback never ran. *)
val commit : Workspace_utils.config -> (unit -> 'a) -> ('a, string) result
