(** Explicit ordinary-account Docker access and terminal session continuation. *)

val account_access_cmd : int Cmdliner.Cmd.t
(** [masc docker-account-access]: lists the actions this account can take, or
    runs the one [--execute] names. *)

val session_resume_cmd : int Cmdliner.Cmd.t
(** [masc docker-session-resume]: goes on with the setup in the new group
    session. *)
