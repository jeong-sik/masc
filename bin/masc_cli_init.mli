(** [masc init] and [masc skills-refresh]: seed a workspace's config root from
    the assets embedded in this binary, and reconcile the builtin Skill
    packages with the ones it ships. *)

type init_scope =
  | All
  | Config_only
  | Skills_only

(** [Every_line] prints one line per file and per Skill. [Summary] leaves the
    routine lines out and still prints the closing count line, failures and
    the Skills kept for operator review. *)
type init_report =
  | Every_line
  | Summary

val init_cmd_exit_with :
  report:init_report -> string -> bool -> init_scope -> bool -> int
(** [init_cmd_exit_with ~report base_path force scope record_default] does what
    [masc init] does and returns its exit code. [masc setup] calls it as one
    step of a longer install. *)

val init_cmd : base_path:string Cmdliner.Term.t -> int Cmdliner.Cmd.t
(** The [init] command. [base_path] is the term every command resolves its
    workspace with. *)

val skills_refresh_cmd : base_path:string Cmdliner.Term.t -> int Cmdliner.Cmd.t
(** The [skills-refresh] command. *)
