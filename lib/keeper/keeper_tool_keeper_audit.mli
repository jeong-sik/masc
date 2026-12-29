(** What [masc_keeper_audit] answers to [caller]. Every caller gets a row for
    each requested Keeper. Discovery alone is paginated. [next_after] advances
    past the last inspected row, including rows hidden by [include_ok]. An
    unreadable directory fails discovery. Each row reports whether the Keeper
    is registered, its phase, whether it runs, and which
    of its files is missing or does not read. The paths, the settings and a
    reader's error go to one who may do [Sandbox_or_stop] to that Keeper (for a
    Keeper nobody registered, to one who holds [CanAdmin]), and [roots] to one
    who holds [CanAdmin]. [withheld] names what a row or the answer left out. *)
val handle :
  caller:Keeper_access.caller ->
  config:Workspace.config -> Yojson.Safe.t -> Keeper_types_profile.tool_result
