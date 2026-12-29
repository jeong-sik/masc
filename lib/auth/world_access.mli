(** Permissions at the entry points of the Dashboard's World view. *)

val read_memory : Masc_domain.permission
val ask_observer : Masc_domain.permission

val for_browser :
  acts:bool -> role:Masc_domain.agent_role -> narrowing:Auth.permission_narrowing -> Yojson.Safe.t
(** Which operations a browser session of this person can request now.
    Each of [read_memory] and [ask_observer] is [allowed], [outside_role],
    [outside_permission_set] or [not_acting]. No statement about the
    visibility of an individual source or the availability of a model. *)
