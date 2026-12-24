(** Dashboard_http_keeper_snapshot — what a caller needs before it changes one
    Keeper's configuration. *)

val keeper_config_json :
  Workspace.config ->
  string ->
  [ `OK | `Not_found ] * Yojson.Safe.t
(** [keeper_config_json config name] answers the named Keeper's [name],
    [config_revision] and [metrics], or [`Not_found] with an [error] when
    [Keeper_meta_store.read_meta] fails or finds no Keeper.

    [config_revision] is the content revision of the Keeper's declaration and
    its runtime assignment, read under the declaration's lock. A caller sends
    it back as [expected_config_revision] when it changes the configuration.
    When it cannot be read it is [{state: "unavailable", detail}].

    [metrics] holds the lifetime [total_turns] and [accounted_usage]: the
    input tokens, output tokens and [cost_usd] of those turns. [cost_usd] is
    null when a turn's price is not known, and [accounted_usage] is null when
    a turn's token use is not known.

    Reads the disk; the caller runs it on the I/O pool. *)
