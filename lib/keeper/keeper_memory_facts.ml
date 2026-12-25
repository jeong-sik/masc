module Types = Keeper_memory_os_types
module Current = Keeper_memory_os_current
module Source = Keeper_memory_source_current
module Events = Keeper_memory_os_events
module Search_history = Keeper_memory_search_history
module By_id = Set_util.StringMap

type ordinary_fact =
  { memory_id : string
  ; fact : Types.fact
  ; merged_from : string list
  ; search_turns : Search_history.occurrence list
  ; events : Events.summary
  }

type ordinary =
  { revision : int
  ; snapshot_sha256 : string
  ; updated_at : float
  ; facts : ordinary_fact list
  ; support_invalidations : Current.support_invalidation list
  }

type t =
  { keeper : string
  ; ordinary : (ordinary option, string) result
  ; source_bound : (Source.t option, string) result
  ; search_history : Search_history.coverage
  ; events_unreadable_lines : int
  ; events_read_error : string option
  }

(* What the commit journal says about where facts went: which were revised
   into which, which were merged into which, and how often each was
   retracted. [shortfall] says why the counts are lower bounds, when they are. *)
type lineage =
  { revisions : Types.revision list
  ; merged_into : string list By_id.t  (** Keyed by the surviving fact. *)
  ; counts : Memory_id_clset.t
  ; shortfall : string option
  }

let shortfall_of
      (coverage : Librarian_observation_laws.Counts.plan)
      (history : Librarian_archive.history)
  =
  match coverage with
  | Complete -> None
  | Live_only ->
    let damage =
      if history.unreadable = 0
      then ""
      else
        Printf.sprintf "%d unreadable or conflicting memory history records. " history.unreadable
    in
    Some
      (damage
       ^ "Only events from the active journal generation were counted. Retraction counts are lower bounds.")
  | Lower_bound when history.unreadable > 0 ->
    Some
      (Printf.sprintf
         "%d unreadable or conflicting memory history records; retraction counts are lower bounds"
         history.unreadable)
  | Lower_bound when Librarian_archive.missing_folded_counters history ->
    Some "older history was folded without complete retraction counts"
  | Lower_bound ->
    Some "Memory journal coverage is incomplete. Retraction counts are lower bounds."
;;

let read_lineage ~keepers_dir ~keeper_id =
  let collect (revisions, merged_into) (fact, removal) =
    match (removal : Librarian_effects.removal) with
    | (Revised_into into | Superseded_by into) when Types.is_ordinary fact ->
      { Types.superseded = Types.memory_id fact; superseded_by = into } :: revisions, merged_into
    | Merged_into into when Types.is_ordinary fact ->
      let absorbed = Types.memory_id fact in
      if String.equal absorbed into
      then revisions, merged_into
      else
        ( revisions
        , By_id.update
            into
            (fun prior -> Some (absorbed :: Option.value ~default:[] prior))
            merged_into )
    | Revised_into _ | Superseded_by _ | Merged_into _ | Retracted _ | Dropped _
    | Support_lost _ | Molted _ -> revisions, merged_into
  in
  Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id
  |> Librarian_archive.history
  |> Result.map_error Private_jsonl_scan.error_to_string
  |> Result.map (fun history ->
    let { Librarian_archive.active = history; counts; coverage } =
      Librarian_archive.lineage history
    in
    let unsequenced =
      List.fold_left
        (fun acc (entry : Librarian_archive.left) -> collect acc (entry.fact, entry.removal))
        ([], By_id.empty)
        history.unsequenced
    in
    let revisions, merged_into =
      List.fold_left
        (fun acc (change : Librarian_memory_change.t) -> List.fold_left collect acc change.removed)
        unsequenced
        history.changes
    in
    { revisions = List.rev revisions
    ; merged_into
    ; counts
    ; shortfall = shortfall_of coverage history
    })
;;

let no_lineage detail =
  { revisions = []
  ; merged_into = By_id.empty
  ; counts = Memory_id_clset.empty
  ; shortfall = Some ("memory commit log lineage read failed: " ^ detail)
  }
;;

let read_ordinary ~keepers_dir ~keeper_id ~lineage ~events ~search_history =
  Current.read_with_snapshot_sha256 ~keepers_dir ~keeper_id
  |> Result.map
       (Option.map (fun ((snapshot : Current.t), snapshot_sha256) ->
          let facts = List.map (fun fact -> Types.memory_id fact, fact) snapshot.facts in
          let summaries =
            Events.summaries_for
              ~memory_ids:(List.map fst facts)
              ~revisions:lineage.revisions
              ~retracted_count:(fun id -> (Memory_id_clset.find lineage.counts id).retracted)
              events
          in
          { revision = snapshot.revision
          ; snapshot_sha256
          ; updated_at = snapshot.updated_at
          ; facts =
              List.map2
                (fun (memory_id, fact) events ->
                   { memory_id
                   ; fact
                   ; merged_from =
                       By_id.find_opt memory_id lineage.merged_into
                       |> Option.value ~default:[]
                       |> List.sort_uniq String.compare
                   ; search_turns = Search_history.turns search_history ~memory_id
                   ; events
                   })
                facts
                summaries
          ; support_invalidations = snapshot.change.invalidated
          }))
;;

let read ~(config : Workspace.config) ~keeper =
  let keepers_dir = (Keeper_memory_writers.binding ~base_path:config.base_path).keepers_dir in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let rows, sidecar_error =
      match Events.read ~keepers_dir ~keeper_id:keeper with
      | Ok rows -> List.map snd rows, None
      | Error error -> [], Some (Events.file_read_error_to_string error)
    in
    let events, undecodable =
      List.partition_map
        (function
          | Ok event -> Either.Left event
          | Error error -> Either.Right error)
        rows
    in
    let lineage =
      match read_lineage ~keepers_dir ~keeper_id:keeper with
      | Ok lineage -> lineage
      | Error detail -> no_lineage detail
    in
    let search_history = Search_history.read ~config ~keeper in
    { keeper
    ; ordinary = read_ordinary ~keepers_dir ~keeper_id:keeper ~lineage ~events ~search_history
    ; source_bound = Source.read_for_keepers_dir ~keepers_dir ~keeper_id:keeper
    ; search_history = Search_history.coverage search_history
    ; events_unreadable_lines = List.length undecodable
    ; events_read_error =
        (match sidecar_error, lineage.shortfall with
         | None, None -> None
         | Some detail, None | None, Some detail -> Some detail
         | Some sidecar, Some journal -> Some (sidecar ^ "; " ^ journal))
    })
;;

let dashboard_surface = "/api/v1/keepers/:name/memory-facts"

let strings_json values = `List (List.map (fun value -> `String value) values)

let search_turn_json (turn : Search_history.occurrence) =
  `Assoc
    [ "turn_ref", `String (Ids.Turn_ref.to_string turn.turn_ref)
    ; "recorded_at", `Float turn.recorded_at
    ; "count", `Int turn.count
    ]
;;

let ordinary_fact_json { memory_id; fact; merged_from; search_turns; events } =
  `Assoc
    [ "claim", `String fact.claim
    ; "category", `String (Types.category_to_string fact.category)
    ; "origin", `String (Types.origin_kind_to_string fact.origin.kind)
    ; "first_seen", `Float fact.first_seen
    ; "last_seen", `Float fact.last_seen
    ; "memory_id", `String memory_id
    ; "basis", Types.basis_to_json fact.basis
    ; "merged_from", strings_json merged_from
    ; ( "events"
      , `Assoc
          (("search_turns", `List (List.map search_turn_json search_turns))
           :: Events.summary_fields events) )
    ]
;;

let support_invalidation_json (invalidation : Current.support_invalidation) =
  `Assoc
    [ "memory_id", `String (Types.memory_id invalidation.fact)
    ; "claim", `String invalidation.fact.claim
    ; "basis", Types.basis_to_json invalidation.fact.basis
    ; "missing_premise_ids", strings_json invalidation.missing_premise_ids
    ]
;;

let source_fact_json (fact : Source.fact) =
  `Assoc
    [ "claim", `String fact.claim
    ; "first_seen", `Float fact.first_seen
    ; "path", `String fact.source.path
    ; "sha256", `String (Keeper_memory_file.digest_to_wire fact.source.sha256)
    ]
;;

let source_invalidation_json (row : Source.invalidation) =
  `Assoc
    [ "source_path", `String row.source_path
    ; "invalidated_at", `Float row.invalidated_at
    ; ( "reason"
      , `String
          (match row.reason with
           | Source.Source_changed -> "source_changed"
           | Source.Source_unavailable -> "source_unavailable") )
    ]
;;

(* A store that could not be read, one that holds nothing, and one that does. *)
let store_json fields_of = function
  | Error detail -> `Assoc [ "read_error", `String detail ]
  | Ok None -> `Assoc [ "present", `Bool false ]
  | Ok (Some store) -> `Assoc (("present", `Bool true) :: fields_of store)
;;

let ordinary_fields { revision; snapshot_sha256; updated_at; facts; support_invalidations } =
  [ "revision", `Int revision
  ; "snapshot_sha256", `String snapshot_sha256
  ; "updated_at", `Float updated_at
  ; "facts", `List (List.map ordinary_fact_json facts)
  ; "support_invalidations", `List (List.map support_invalidation_json support_invalidations)
  ]
;;

let source_bound_fields (store : Source.t) =
  [ "revision", `Int store.revision
  ; "updated_at", `Float store.updated_at
  ; "facts", `List (List.map source_fact_json store.facts)
  ; "invalidations", `List (List.map source_invalidation_json store.invalidations)
  ]
;;

let search_history_json (coverage : Search_history.coverage) =
  `Assoc
    [ "source", `String Search_history.source
    ; "scope", `String Search_history.scope
    ; ( "status"
      , `String
          (match coverage.status with
           | Status_available -> "available"
           | Status_partial -> "partial"
           | Status_absent -> "absent"
           | Status_unavailable -> "unavailable") )
    ; "unreadable_rows", `Int coverage.unreadable_rows
    ; "unlinked_searches", `Int coverage.unlinked_searches
    ]
;;

let to_json t =
  `Assoc
    [ "keeper", `String t.keeper
    ; "dashboard_surface", `String dashboard_surface
    ; "ordinary", store_json ordinary_fields t.ordinary
    ; "source_bound", store_json source_bound_fields t.source_bound
    ; "search_history", search_history_json t.search_history
    ; "events_unreadable_lines", `Int t.events_unreadable_lines
    ; "events_read_error", Json_util.string_opt_to_json t.events_read_error
    ]
;;
