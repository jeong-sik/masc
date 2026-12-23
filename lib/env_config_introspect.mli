(** Env_config_introspect — root-level config introspection
    wrapper.

    The canonical category definitions, masking rules, and source
    attribution live in [Env_config_snapshot] inside the
    [masc_config] sub-library. This wrapper adds root-runtime
    metadata that is only available from the main server library
    ([Build_version.current], [Server_startup_state.elapsed_since_start],
    [Sys.ocaml_version], the live PID, and the build-time commit stamp
    surfaced by [Build_identity]).

    Internal helper [server_meta] is hidden. *)

val to_json_filtered :
  ?cat:string ->
  unit ->
  Yojson.Safe.t
(** The snapshot as a JSON object with the [server], [generated_at] and
    [categories] keys. [server] embeds version, git_commit, ocaml_version,
    uptime_seconds and pid. [cat] keeps only the category whose key equals
    it (case-sensitive), none when no key does; without [cat] every category
    of {!Env_config_snapshot.all_categories} is there. Read by
    [Tool_misc_introspection]. *)
