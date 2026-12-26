(** An account of keepers' execution lanes for a person, one row per keeper
    whose sandbox they reach: what {!Keeper_tool_lane_status} tells a keeper
    about its own lane, read for all of them at once.

    A projection of what this process learned from its own probes and
    dispatches. Reads keeper metas and endpoint declarations, dispatches nothing,
    starts no guest and stores nothing, so it is empty for a keeper whose lane
    has not been asked since the server started, and a server restart empties
    it. Each row's [probe.observed_at_unix] says how old its shim reading is. *)

type error =
  | Keeper_names_unread of string
  | Keeper_meta_unread of { keeper : string; detail : string }
      (** A keeper whose meta cannot be read has no lane to describe; the
          whole answer refuses rather than leave that keeper out of a list
          that looks complete. *)

val json :
  config:Workspace.config
  -> reaches_sandbox:(string -> bool)
  -> (Yojson.Safe.t, error) result
(** [server_release], and [keepers]: rows sorted by keeper name, each
    [keeper] plus {!Keeper_tool_lane_status.own_lane}'s document for it. A row
    names the machine a keeper runs on and what failed there, so a keeper the
    reader does not reach ([reaches_sandbox]) has no row and its meta is not
    read. *)

val error_detail : error -> string
