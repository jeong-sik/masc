(** The git setup of a Keeper's root on a remote_ssh endpoint, where an Effect
    command's HOME is the Keeper's root and git reads the config under it
    (RFC effect-mode-stays-inside-the-keeper-root D4). Each value here is one
    line for the endpoint's shell. The session that runs it has the account's
    HOME; [keeper_root] is the HOME the line writes under. Both lines name
    the file written, [keeper_root]/.gitconfig, as GIT_CONFIG_GLOBAL: a
    session whose profile exports that variable would otherwise send the
    writes to the file it names, while the Keeper's git reads the file under
    its root. *)

val setup_git_command : keeper_root:string -> gh_dir:string -> string
(** gh writes its credential helper into the git config under [keeper_root],
    from the login [gh_dir] holds. *)

val copy_email_command : keeper_root:string -> string
(** The author's email of the account whose session runs the line, when the
    account's own git configuration under its HOME has one, and written under
    [keeper_root]. It replaces an email the root already had, and only then:
    a session without one leaves the file as it was. A profile's
    GIT_CONFIG_GLOBAL is left out of the read, as it is out of the payload's
    environment. *)

val commands : keeper_root:string -> gh_dir:string -> string list
(** Both lines, the helper first. *)
