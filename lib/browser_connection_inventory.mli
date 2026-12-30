(** Read-only, sequential browser-worker observations. This inventory grants
    no control and is revalidated by a later explicit browser call. *)
type issue =
  | Source_unavailable of {instance_id:string; browser:Browser_lane.browser; message:string}
  | Source_unreadable of {instance_id:string; browser:Browser_lane.browser; message:string}
  | Source_unready of {instance_id:string; browser:Browser_lane.browser; reason:Lane_addon_unready.reason; message:string}
  | Duplicate_client of {client_id:Browser_lane.client_id; instances:string list}
  | Duplicate_ego_space of {space_id:int; instances:string list}
  | Ego_user_owned_space of {instance_id:string; space:string; observed_at:float}
  | Ego_space_missing of {instance_id:string; space:string; space_id:int; observed_at:float}
  | Ego_end_unconfirmed of {instance_id:string; space:string; space_id:int; observed_at:float}
val breaks_completeness : issue -> bool
(** A lane fact the worker answered whole (an ego task Space that is refused
    or ended, see {!Browser_addon_observation.unavailable}) does
    not break inventory completeness; a worker that did not answer, an
    unreadable answer or a duplicate controller does. The server and the
    TUI agree through this one predicate. *)
val issues_to_json : issue list -> Yojson.Safe.t
val doubt_of_unready : Lane_addon_unready.reason -> Browser_selection.doubt
val doubts_of_conflicts : Browser_addon_observation.live_conflict list -> Browser_lane.client_info list ->
  (Browser_lane.browser * Browser_selection.doubt) list
(** What an installation that does not serve, and a client that has more than
    one controller, leave unknown about their browser. *)
type observation = {instance_id:string; browser:Browser_lane.browser; published:Browser_addon_observation.published}
type t
val build : observations:observation list -> issues:issue list -> t
(** Keep valid rows from readable workers; exclude every duplicate client ID
    and every controller advertising a conflicting native Ego Space ID.
    [automatic] follows {!Browser_selection.choose}, so an issue of one browser
    does not hold back another.
    With several workers only concrete live UUIDs can be recommended. *)
val to_json : t -> Yojson.Safe.t
(** [clients], [inventoryIssues], [inventoryComplete], [automatic]. One-worker
    complete observations retain the existing browser-selection policy. *)
