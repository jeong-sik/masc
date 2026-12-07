(** What the operator added to Muse for their own sessions: installed plugins
    and personal skills.

    A Muse host loads the operator's installed plugins, and a plugin's hooks,
    reminders and MCP servers run in every session the host serves. In MASC's
    Keeper sessions on 2026-11-26/27 the hooks of one installed plugin ran
    8,013 times in a day and failed every time, because the command they call
    is not installed. The host also puts the operator's personal skills and
    the installed plugins' skills in every run's skill catalog (#54680).
    [muse acp] 1.4.25 has no switch that leaves all of it out. It turns one
    runtime capability off for one process with
    [-c runtime_capabilities.<stable id>.enabled=false], and named skills off
    with [-c skills.activation.user] and [-c skills.activation.plugin]. This
    module reads the ids and paths the host would load, so the host can be
    started with each of them off.

    [muse plugins list --json] names the installed plugins in
    [plugins[].record.id]. [muse plugins inspect <id> --json] names one
    plugin's runtime capabilities in
    [runtime_capabilities[].candidate.stable_id], and its skills in the
    [effective_capabilities[]] entries of kind [skill], by [stable_id]. What
    Muse bundles ([tbh-reminders] and its bundled plugins) is not an installed
    plugin and is not listed. [muse skills list --source user --json] names
    the personal skills in [skills[].path]: those of [~/.agents/skills],
    [~/.claude/skills], [$CODEX_HOME/skills] and Muse's own user skill
    folder. *)

type t =
  { runtime_capability_ids : string list
    (** Every runtime capability stable id of every installed plugin. *)
  ; plugin_skill_ids : string list
    (** Every skill stable id of every installed plugin. *)
  ; user_skill_paths : string list
    (** Every personal skill, by the path the host names it with, such as
        [$HOME/.claude/skills/<name>/SKILL.md]. *)
  }

val empty : t
(** Nothing to switch off: what a host other than Muse is started with. *)

type failure =
  | Did_not_start of Process_eio.spawn_refusal
      (** No process was started, as when the executable is missing. *)
  | Command_failed of string
      (** The command ran but did not exit 0 within its deadline, or its run
          raised. The text says which, with its stderr when it wrote any. *)
  | Unreadable_output of string
      (** The command exited 0 but its output was not the JSON shape above. *)

type error =
  { argv : string list
  ; failure : failure
  }

val failure_to_string : failure -> string

val plugin_ids_of_list : string -> (string list, string) result
(** The plugin ids in the output of [muse plugins list --json]. *)

val capability_ids_of_inspect : string -> (string list, string) result
(** The runtime capability stable ids in the output of
    [muse plugins inspect <id> --json]. *)

val skill_ids_of_inspect : string -> (string list, string) result
(** The skill stable ids in the output of [muse plugins inspect <id> --json].
    Effective capabilities of other kinds, such as commands, are left out. *)

val user_skill_paths_of_list : string -> (string list, string) result
(** The skill paths in the output of [muse skills list --source user --json]. *)

val read
  :  proc_mgr:[> [> `Generic ] Eio.Process.mgr_ty ] Eio.Resource.t
  -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t
  -> ?cwd:Eio.Fs.dir_ty Eio.Path.t
  -> env:string array
  -> cli_path:string
  -> unit
  -> (t, error) result
(** What the host would load, in the order the host lists it: the installed
    plugins first, then the personal skills. [cli_path], [cwd] and [env] are
    the host's, so the commands read the plugin and skill stores the host will
    load. The preparation is bounded by command output size and execution
    deadlines. A successful preparation inspects the full list without a
    separate entry limit. *)
