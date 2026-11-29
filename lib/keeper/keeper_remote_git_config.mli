(** The git setup of a Keeper's root on a remote_ssh endpoint, where an Effect
    command's HOME is the Keeper's root and git reads the config under it
    (RFC effect-mode-stays-inside-the-keeper-root D4). Each value here is one
    line for the endpoint's shell. The session that runs it has the account's
    HOME; [keeper_root] is the HOME the line writes under. *)

val setup_git_command : keeper_root:string -> gh_dir:string -> string
(** gh writes its credential helper into the git config under [keeper_root],
    from the login [gh_dir] holds. *)

val copy_email_command : keeper_root:string -> string
(** The author's email of the account whose session runs the line, when the
    account has one, written under [keeper_root]. It replaces an email the
    root already had. A session without one leaves the file as it was. *)

val commands : keeper_root:string -> gh_dir:string -> string list
(** Both lines, the helper first. *)
