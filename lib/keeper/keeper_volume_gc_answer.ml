type outcome_kind =
  | Kept
  | Reclaim_candidate
  | Reclaimed
  | Reclaim_failed

type verdict =
  { keeper_name : string
  ; work_volume : string option
  ; build_volume : string option
  ; kind : outcome_kind
  ; outcome : string
  }

type t =
  { executed : bool
  ; image_given : bool
  ; foreign_volumes : string list
  ; keepers : verdict list
  ; unlisted_keepers : string list
  }

type summary =
  { kept : int
  ; reclaim_candidates : int
  ; reclaimed : int
  ; reclaim_failed : int
  }

let outcome_kind_to_string = function
  | Kept -> "kept"
  | Reclaim_candidate -> "reclaim_candidate"
  | Reclaimed -> "reclaimed"
  | Reclaim_failed -> "reclaim_failed"
;;

let kind_of_outcome : Keeper_volume_gc.keeper_outcome -> outcome_kind = function
  | Kept _ -> Kept
  | Reclaim_candidate -> Reclaim_candidate
  | Reclaimed -> Reclaimed
  | Reclaim_failed _ -> Reclaim_failed
;;

let of_report ~executed ~image_given (report : Keeper_volume_gc.report) =
  let verdict (v : Keeper_volume_gc.keeper_verdict) =
    { keeper_name = v.keeper_name
    ; work_volume = v.work_volume
    ; build_volume = v.build_volume
    ; kind = kind_of_outcome v.outcome
    ; outcome = Keeper_volume_gc.keeper_outcome_to_string v.outcome
    }
  in
  { executed
  ; image_given
  ; foreign_volumes = report.foreign_volumes
  ; keepers = List.map verdict report.keepers
  ; unlisted_keepers = report.unlisted_keepers
  }
;;

let summary t =
  List.fold_left
    (fun s v ->
       match v.kind with
       | Kept -> { s with kept = s.kept + 1 }
       | Reclaim_candidate -> { s with reclaim_candidates = s.reclaim_candidates + 1 }
       | Reclaimed -> { s with reclaimed = s.reclaimed + 1 }
       | Reclaim_failed -> { s with reclaim_failed = s.reclaim_failed + 1 })
    { kept = 0; reclaim_candidates = 0; reclaimed = 0; reclaim_failed = 0 }
    t.keepers
;;

let reclaim_candidates t =
  List.filter_map
    (fun v ->
       match v.kind with
       | Reclaim_candidate -> Some v.keeper_name
       | Kept | Reclaimed | Reclaim_failed -> None)
    t.keepers
;;

let option_volume = function
  | None -> `Null
  | Some volume_name -> `String volume_name
;;

let verdict_to_json v =
  `Assoc
    [ "keeper_name", `String v.keeper_name
    ; "work_volume", option_volume v.work_volume
    ; "build_volume", option_volume v.build_volume
    ; "outcome_kind", `String (outcome_kind_to_string v.kind)
    ; "outcome", `String v.outcome
    ]
;;

let summary_to_json s =
  `Assoc
    [ "kept", `Int s.kept
    ; "reclaim_candidates", `Int s.reclaim_candidates
    ; "reclaimed", `Int s.reclaimed
    ; "reclaim_failed", `Int s.reclaim_failed
    ]
;;

let to_json t =
  `Assoc
    [ "executed", `Bool t.executed
    ; "image_given", `Bool t.image_given
    ; "foreign_volumes", `List (List.map (fun name -> `String name) t.foreign_volumes)
    ; "keepers", `List (List.map verdict_to_json t.keepers)
    ; "unlisted_keepers", `List (List.map (fun name -> `String name) t.unlisted_keepers)
    ; "summary", summary_to_json (summary t)
    ]
;;
