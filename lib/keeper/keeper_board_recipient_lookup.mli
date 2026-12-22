(** The Keeper side of the Board recipient lookup.

    A name written after [@] is declared when a persisted Keeper answers to it.
    That is the question the Board asks when it routes a post to a Keeper
    ({!Keeper_lane_mentions.effective_target_ids}): the Keeper's
    [mention_targets] when it has any, else its own name.  The recipient is the
    name itself in lower case, an alias as well as a Keeper's own name, because
    the router matches a recorded target against those names.  The server
    hands this to {!Board_dispatch.init_jsonl}.

    A Keeper that a person owns answers to its name too, but the router delivers
    it no post ({!Keeper_board_audience.route_for_keeper}). Naming it addresses
    its owner, who can read the post. *)

val answers : Keeper_meta_contract.keeper_meta -> Keeper_identity.Keeper_id.t -> bool
(** [answers meta id] is [true] when [id] is one of the names the Keeper with
    effective settings [meta] answers to
    ({!Keeper_lane_mentions.effective_target_ids}). The lookup below and the
    broadcast mention path both take a Keeper's own name only when this holds.
    A broadcast names one Keeper; the Board router delivers a recorded name to
    every Keeper that answers to it, so when an own name is also another
    Keeper's alias the Board reaches both and the broadcast the owner alone. *)

val make : config:Workspace.config -> Recipient_lookup.t
(** [make ~config] retains the resolved workspace configuration for the lookup's
    lifetime. Each write reads fresh Keeper settings from that same workspace;
    later ambient base-path changes cannot redirect the lookup.

    It answers for each candidate:

    - A candidate that cannot be a Keeper name ({!Keeper_id.Keeper_name.of_string}:
      a path component of at most 128 bytes) is never used to build an own-name
      file path. It can still be a declared alias, which is found by the scan.
    - A Keeper's own name is declared when that Keeper answers to it. The
      written name is case-folded, and a Keeper name is already lowercase
      ({!Keeper_id.Keeper_name.of_string}), so the folded name is the one file
      a Keeper's own settings can be in. A Keeper whose [mention_targets]
      leave its own name out does not answer to it, so the name is looked up
      among the aliases like any other. A matching own name retains priority
      over alias collisions. The router compares the recorded target with
      each Keeper's effective target list, subject to its separate
      suppression of signals authored by that Keeper. The own-name shortcut
      requires the observed filename spelling and payload name to match
      exactly. The lookup lists persisted names even for the canonical
      shortcut (a listing error fails the lookup), but it does not read
      unrelated settings on that shortcut. The metadata read and filename
      listing are separate observations: concurrent replacement can mix them,
      so this is not an atomic or latest-state ownership guarantee.
    - An alias is found by reading every Keeper's settings, once for the write
      and only if a name needs it.  One unreadable setting, or two Keepers
      claiming one alias, fails the lookup.  The detail names the Keeper or the
      alias, and the write is refused.
    - In a process that published multi-account access, a name no settings
      declare is declared when the authorization log names it as the engine
      name of a person's Keeper: until the engine has started that Keeper
      from its definition, it has no settings. The log is read at most once
      per write and only for such a name. A log that cannot be trusted fails
      the lookup. Another process reads no log.
    - A declared name the Board cannot hold as an identity (longer than 64
      bytes) fails the lookup. An undeclared name remains unresolved after a
      successful scan; a scan failure is still an error.
    - A Keeper file this build cannot decode as the current schema fails the
      lookup too, whether the name is that Keeper's or a scan reaches it, and so
      do filesystem errors from a read: neither is taken for "no such Keeper".
      The lookup's read wrapper catches [Sys_error] and [Unix.Unix_error]; it
      does not catch cancellation. *)
