(** Read-only original Task observations from the two active dated stores. *)
type source = Activity | Audit
val sources : source list
(** Every source, in the order a day's two files are read. *)
type availability = Observed | Not_created
type cursor
type error =
  | Invalid_request
  | Invalid_cursor
  | Source_changed
  | Invalid_event of { file : string; offset : int }
  | Invalid_layout of { entry : string }
  | Source_unavailable
val cursor_to_string : cursor -> string
val cursor_of_string : string -> (cursor, error) result
type event =
  { source : source
  ; file : string
  ; offset : int
  ; row : Yojson.Safe.t
  ; after : cursor }
(** One original row of the Task: the store it was written to, its dated
    file relative to the workspace, the byte where the row starts, and the
    row as written. Passing [after] back as [?cursor] reads the rows older
    than this one, so it is the cursor of this event in a connection. *)
type page =
  { task_id : string
  ; cursor : cursor option
  ; sources : (source * availability) list
  ; events : event list
  ; next_cursor : cursor option }
val read : config:Workspace_core.config -> task_id:string -> max_events:int ->
  ?cursor:cursor -> unit -> (page, error) result
(** Newest dated file first, activity before audit within the same day file,
    then reverse physical row order. This is source order, not a merged event
    timestamp order or a count of state transitions. Each event preserves its
    source, relative file, byte offset and original JSON row. Distinct lifecycle
    and audit observations are never heuristically deduplicated.

    [max_events] controls one response, never total history. Continuations bind
    the Task/workspace, both source inventories and original physical boundary.
    Appends above each source's captured ceiling are excluded. Removal,
    replacement, truncation, changed anchors, malformed data and layout refuse
    advancement. A source not yet created is explicitly reported and pinned;
    unreadable sources and both absent are errors. Reads use bounded transfer
    blocks plus the current row, independent of the dated file's size; rows
    may span any number of blocks. Post-read directory, descriptor, and
    inventory verification guarantees that the observed sources did not change
    while the page was read, not that the returned page reflects mutations
    occurring after [read] returns. Cached segment indices re-verify file
    snapshots (requiring unchanged modification/change timestamps whenever file
    size is unchanged), 64 KiB block digests (all blocks up to 512 KiB, and
    boundary blocks with row-boundary anchors on larger growing files), and
    every materialized row before emission. Exhaustion applies only to
    the observed stored prefix, never deleted/retained-away history. *)
val to_json : page -> Yojson.Safe.t
