(** The connector timeline's read of the Keeper Gate. *)

val scoped_json :
  base_path:string ->
  keepers:string list ->
  decides:(string -> bool) option ->
  principal:(string -> string option) ->
  limit:int ->
  window_minutes:int ->
  Yojson.Safe.t
(** The Gate queue and the decisions of the last [window_minutes], capped at
    [limit] rows, of [keepers]: the Keepers the caller may read. Workspace
    rules, judge configuration and storage diagnostics are left out. Without
    [decides] the rows hold no input. With it they hold the masked input, and
    the original of the Keepers whose requests the caller may decide.
    [principal] names whom each Keeper acts as, for the identity labels in
    ["identity_operations"].

    ["recent_resolved"] holds the rows and ["recent_resolved_page"] the bounds
    that produced them ([returned], [matched], [limit], [window_minutes],
    [truncated], [scan_exhausted]), so a reader can tell a complete history
    from the newest slice of a larger one. *)
