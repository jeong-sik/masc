(** [.masc/runtime_params.json], where a server up to 0.90 kept settings apart
    from runtime.toml.

    Nothing reads its values now. A start that went on without them would undo
    what the operator chose before anyone could read a warning: a messenger
    would answer more people, a cleanup that was off would delete folders, and
    finished schedules would go for good. So a server does not start, and the
    deployment check does not pass, until the values are written in
    runtime.toml and the file is gone. *)

val filename : string
(** The file's name below [<base>/.masc]. *)

val check : base_path:string -> (unit, string) result
(** [Ok ()] when there is no file, or it is blank or holds no setting.
    [Error] names the settings it holds, or says why it cannot be read, and
    what to do. *)
