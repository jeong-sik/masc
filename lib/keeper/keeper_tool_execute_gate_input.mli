(** The Gate input an Execute call submits, and the way back from it.

    The producer owns the argument schema and the effect encoding, so it owns
    the inversion too: the replay path only decides whether to spend the
    grant. *)

val make :
  input:Yojson.Safe.t ->
  stdin:Tool_output.artifact_ref option ->
  cwd:string ->
  sandbox_profile:string ->
  sandbox_target:string ->
  ssh_endpoint:Exec_ssh_endpoint.t option ->
  network_mode:Keeper_types_profile_sandbox.network_mode ->
  Yojson.Safe.t
(** The tool arguments with the resolved [cwd] upserted into them, wrapped
    with the [cwd], sandbox profile, target, and configured network mode the
    approval is granted under. [ssh_endpoint] is the declaration of the SSH
    endpoint the command runs on, [None] on any other route: [sandbox_target]
    names an SSH route by host alone, so the declaration is what tells two
    accounts on one host apart, and an approval replayed after the declaration
    changed no longer matches. [stdin] is the stored result the command reads,
    whose size and preview the arguments do not show; carrying the store's own
    reference also keeps the result from the blob sweep while the approval
    waits. *)

val replay_args : Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** Recover the approved tool arguments from the stored Gate input.

    The Gate request wraps the arguments with execution context rather than
    re-encoding them, so the approved arguments are returned verbatim —
    including the [cwd] the submitting turn resolved and upserted into them.
    Replaying that [cwd] is the point: the approval describes one working
    directory, and re-deriving the current turn's default would execute
    somewhere the operator never saw.

    The envelope's sibling [cwd]/[sandbox_profile]/[sandbox_target]/[network_mode]
    fields stay behind. The handler re-derives the sandbox from the current
    turn and rebuilds the envelope, so a sandbox that moved between approval
    and replay produces a different canonical input and fails the match rather
    than executing under a profile the approval did not describe. *)
