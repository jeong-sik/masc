(** The connector timeline's read of the Keeper Gate. *)

val scoped_json :
  scope:Keeper_approval.Audit.resolution_scope ->
  base_path:string ->
  keepers:string list ->
  decision_route:(Keeper_approval_queue_rules_types.pending_approval ->
                  Keeper_approval_reviewer.route option) ->
  principal:(string -> string option) ->
  limit:int ->
  window_minutes:int ->
  Yojson.Safe.t
(** The Gate queue and the decisions of the last [window_minutes], capped at
    [limit] rows, of [keepers]: the Keepers the caller may read. A part that
    could not be read is [null]; storage diagnostics are left out. Every row
    holds the masked input. [decision_route] decides for each entry which
    controls and, for a dashboard Gate decision, original input it may show.
    [principal] names whom each Keeper acts as, for the identity labels in
    ["identity_operations"].

    [scope] affects only completed decisions. ["resolution_scope"] echoes
    the selection even if the queue or history could not be read.
    ["recent_resolved"] holds the rows and ["recent_resolved_page"] the bounds
    that produced them ([returned], [matched], [limit], [window_minutes],
    [truncated], [scan_exhausted]), so a reader can tell a complete history
    from the newest slice of a larger one. *)
