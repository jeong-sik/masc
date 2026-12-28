module Types = Keeper_memory_os_types
module Current = Keeper_memory_os_current

type dropped_fact =
  { memory_id : string
  ; reason : string
  }

type change =
  { added : Types.fact list
  ; removed : Types.fact list
  ; retained : int option
  ; invalidated : Current.support_invalidation list
  }

type commit =
  { recorded_at : float
  ; revision : int
  ; source : Current.source
  ; change : change
  ; dropped : dropped_fact list
  }

type entry =
  { structural_id : string
  ; row : (commit, string) result
  }

type t =
  { keeper : string
  ; entries : entry list
  ; undecodable_lines : int
  ; activity : Keeper_memory_activity.t option
  }

let default_limit = 50
let max_limit = 500

let undecodable_to_string = function
  | Librarian_log_store.Not_json -> "commit log line is not valid JSON"
  | Librarian_log_store.Inconsistent fault -> Librarian_log_store.inconsistency_to_string fault
  | Librarian_log_store.Malformed error -> Types.wire_error_to_string error
;;

let structural_id ~keeper line_offset =
  Printf.sprintf "memory:journal:%d:%s:%d" (String.length keeper) keeper line_offset
;;

let support_invalidation ((fact : Types.fact), (removal : Librarian_effects.removal)) =
  match removal, fact.basis with
  | Support_lost { missing }, Derived _ ->
    (match List.filter Types.is_memory_id missing |> List.sort_uniq String.compare with
     | [] -> None
     | missing_premise_ids -> Some { Current.fact; missing_premise_ids })
  | Support_lost _, Observed _
  | ( ( Dropped _ | Merged_into _ | Revised_into _ | Superseded_by _ | Retracted _ | Molted _ )
    , (Observed _ | Derived _) ) -> None
;;

let dropped_fact ((fact : Types.fact), (removal : Librarian_effects.removal)) =
  match removal with
  | Dropped { reason } | Retracted { reason; _ } | Molted { reason } ->
    if String_util.is_blank reason
    then None
    else Some { memory_id = Types.memory_id fact; reason }
  | Merged_into _ | Revised_into _ | Superseded_by _ | Support_lost _ -> None
;;

let commit_of ((commit : Librarian_log.commit), retained) =
  let removed = commit.effects.removed in
  { recorded_at = commit.at
  ; revision = commit.revision
  ; source = Librarian_log.memory_source commit.cause
  ; change =
      { added = commit.effects.added
      ; removed = List.map fst removed
      ; retained
      ; invalidated = List.filter_map support_invalidation removed
      }
  ; dropped = List.filter_map dropped_fact removed
  }
;;

let read ~(config : Workspace.config) ~keeper ~limit ~with_activity =
  let limit = limit |> max 1 |> min max_limit in
  let keepers_dir = (Keeper_memory_writers.binding ~base_path:config.base_path).keepers_dir in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Keeper_memory_journal_outcome.recent_inline ~keepers_dir ~keeper_id:keeper ~limit
    |> Result.map (fun lines ->
      let entries =
        List.map
          (fun (line_offset, line) ->
             { structural_id = structural_id ~keeper line_offset
             ; row = Result.map_error undecodable_to_string (Result.map commit_of line)
             })
          lines
      in
      { keeper
      ; entries
      ; undecodable_lines =
          List.length (List.filter (fun entry -> Result.is_error entry.row) entries)
      ; activity =
          (if with_activity
           then Some (Keeper_memory_activity.read ~keepers_dir ~keeper_id:keeper ~limit)
           else None)
      }))
;;

let dashboard_surface = "/api/v1/keepers/:name/memory-journal"

let dropped_fact_json { memory_id; reason } =
  `Assoc [ "memory_id", `String memory_id; "reason", `String reason ]
;;

let entry_json { structural_id; row } =
  `Assoc
    (("structural_id", `String structural_id)
     ::
     (match row with
      | Error error -> [ "ok", `Bool false; "error", `String error ]
      | Ok { recorded_at; revision; source; change; dropped } ->
        [ "ok", `Bool true
        ; "outcome", `String "committed"
        ; "recorded_at", `Float recorded_at
        ; "revision", `Int revision
        ; "source", Keeper_memory_os_snapshot_codec.source_to_json source
        ; ( "change"
          , Keeper_memory_os_snapshot_codec.change_json
              ~added:change.added
              ~removed:change.removed
              ~retained:change.retained
              ~invalidated:change.invalidated )
        ]
        @
        if List.is_empty dropped
        then []
        else [ "dropped", `List (List.map dropped_fact_json dropped) ]))
;;

let to_json { keeper; entries; undecodable_lines; activity } =
  `Assoc
    ([ "keeper", `String keeper
     ; "dashboard_surface", `String dashboard_surface
     ; "returned", `Int (List.length entries)
     ; "undecodable_lines", `Int undecodable_lines
     ; "entries", `List (List.map entry_json entries)
     ]
     @
     match activity with
     | None -> []
     | Some activity -> [ "activity", Keeper_memory_activity.to_json activity ])
;;

let read_error_to_json ~keeper detail =
  `Assoc [ "keeper", `String keeper; "read_error", `String detail ]
;;
