(** Deletes what Claude Code stored on disk for one project folder. *)

(** What {!Runtime_claude_code.purge_project} did with the copy Claude Code keeps of a project. *)
type project_purge =
  | Project_purged  (** [claude purge --yes] exited 0. *)
  | Project_not_purged of string
      (** The CLI was not asked, or did not exit 0: it is older than
          2.1.288, the first to name [claude purge], its version could not be
          read, it did not end within the bound, or it did not start. A CLI
          that holds no state of the project exits 1 as well (2.1.322), so
          this does not say that a copy is there. The detail can name a path
          of the server. *)

val purge_project_with_program :
  mgr:_ Eio.Process.mgr -> clock:_ Eio.Time.clock -> cwd:_ Eio.Path.t ->
  account:'a Runtime_account_access.authorized -> cli_path:string -> timeout_s:float ->
  project:string -> project_purge
