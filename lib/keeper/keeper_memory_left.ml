module Types = Keeper_memory_os_types
module StringSet = Set_util.StringSet
module StringMap = Set_util.StringMap

type how =
  | Merged
  | Revised
  | Superseded

type absorbed =
  { left : Librarian_archive.left
  ; how : how
  ; named_into : string
  ; into : string
  ; into_current : bool
  }

type why =
  | Dropped of { reason : string }
  | Retracted of
      { by : Librarian_effects.actor
      ; reason : string
      }
  | Support_lost of { missing : string list }
  | Molted of { reason : string }

type dropped =
  { left : Librarian_archive.left
  ; why : why
  }

type t =
  { absorbed : absorbed list
  ; dropped : dropped list
  ; unreadable : int
  }

(* Every removal is one of the two: another fact took the place, or none did. *)
type sorted =
  | Taken of how * string
  | Ended of why

let sort_removal : Librarian_effects.removal -> sorted = function
  | Merged_into into -> Taken (Merged, into)
  | Revised_into into -> Taken (Revised, into)
  | Superseded_by into -> Taken (Superseded, into)
  | Dropped { reason } -> Ended (Dropped { reason })
  | Retracted { by; reason } -> Ended (Retracted { by; reason })
  | Support_lost { missing } -> Ended (Support_lost { missing })
  | Molted { reason } -> Ended (Molted { reason })
;;

(* A search may follow a chain to a merged fact. A refused correction
   can only point to a one-to-one replacement created in this commit. *)
let single_replacement (effects : Librarian_effects.t) ~memory_id =
  let changes = List.map (fun (fact, why) ->
    Types.memory_id fact, sort_removal why) effects.removed
  in
  let ( let* ) = Option.bind in
  let* into =
    match List.filter (fun (id, _) -> String.equal id memory_id) changes with
    | [ _, Taken ((Revised | Superseded), into) ] -> Some into
    | [ _, (Taken (Merged, _) | Ended _) ] | [] | _ :: _ :: _ -> None
  in
  let names_successor (_, change) =
    match change with
    | Taken (_, id) -> String.equal id into
    | Ended _ -> false
  in
  let added = List.map Types.memory_id effects.added in
  if Types.is_ordinary_memory_id memory_id && Types.is_ordinary_memory_id into
     && List.length (List.filter names_successor changes) = 1
     && List.length (List.filter (String.equal into) added) = 1
     && not (List.mem memory_id added || List.mem_assoc into changes)
     && not (List.mem into effects.touched || List.mem memory_id effects.touched)
  then Some into
  else None
;;

(* [named] maps a fact that left for another fact to that fact's id. *)
let rec walk ~current ~named ~passed id =
  if StringSet.mem id current
  then id
  else (
    match StringMap.find_opt id named with
    | None -> id
    | Some next when StringSet.mem next passed -> id
    | Some next -> walk ~current ~named ~passed:(StringSet.add id passed) next)
;;

let read_using lookup ~keepers_dir ~keeper_id ~current =
  let path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  match lookup path ~current with
  | Error error -> Error (Private_jsonl_scan.error_to_string error)
  | Ok ({ Librarian_archive.left; unreadable }, journal) ->
    let sorted =
      List.filter_map (fun (entry : Librarian_archive.left) ->
        if Types.is_ordinary entry.fact then Some (entry, sort_removal entry.removal) else None) left
    in
    let named =
      List.fold_left
        (fun named ((entry : Librarian_archive.left), sorted) ->
           match sorted with
           | Taken (_, into) -> StringMap.add (Types.memory_id entry.fact) into named
           | Ended _ -> named)
        StringMap.empty
        sorted
    in
    let current_ids =
      List.fold_left
        (fun ids fact -> StringSet.add (Types.memory_id fact) ids)
        StringSet.empty
        current
    in
    let absorbed, dropped =
      List.partition_map
        (fun ((entry : Librarian_archive.left), sorted) ->
           match sorted with
           | Taken (how, named_into) ->
             let into =
               walk
                 ~current:current_ids
                 ~named
                 ~passed:(StringSet.singleton (Types.memory_id entry.fact))
                 named_into
             in
             Either.Left
               { left = entry; how; named_into; into; into_current = StringSet.mem into current_ids }
           | Ended why -> Either.Right { left = entry; why })
        sorted
    in
    Ok ({ absorbed; dropped; unreadable }, journal)
;;

let read_with_journal = read_using Librarian_archive.read_with_journal
let read_for_ledger = read_using Librarian_archive.read_for_ledger

let read ~keepers_dir ~keeper_id ~current =
  Result.map fst (read_with_journal ~keepers_dir ~keeper_id ~current)
;;

let how_to_string = function
  | Merged -> "merged"
  | Revised -> "revised"
  | Superseded -> "superseded"
;;

let fact_fields (left : Librarian_archive.left) =
  let fact = left.fact in
  [ "text", `String fact.Types.claim
  ; "memory_id", `String (Types.memory_id fact)
  ; "category", `String (Types.category_to_string fact.Types.category)
  ; "basis", Types.basis_to_json fact.Types.basis
  ]
;;

let left_at (left : Librarian_archive.left) =
  Keeper_memory_time.json left.at
;;

let absorbed_to_json ({ left; how; into; into_current; _ } : absorbed) =
  `Assoc
    (fact_fields left
     @ [ "store", `String "absorbed_memory"
       ; "how", `String (how_to_string how)
       ; "into", `String into
       ; "into_current", `Bool into_current
       ; "absorbed_at", left_at left
       ])
;;

let removed_by : Librarian_effects.actor -> string = function
  | Keeper -> "keeper"
  | Operator (_ : string) -> "operator"
;;

let why_fields = function
  | Dropped { reason } ->
    [ "removal", `String "dropped"; "removed_by", `String "librarian"; "reason", `String reason ]
  | Retracted { by; reason } ->
    [ "removal", `String "retracted"
    ; "removed_by", `String (removed_by by)
    ; "reason", `String reason
    ]
  | Support_lost { missing } ->
    [ "removal", `String "support_lost"
    ; "missing_premises", `List (List.map (fun id -> `String id) missing)
    ]
  | Molted { reason } ->
    [ "removal", `String "molted"
    ; "removed_by", `String "librarian"
    ; "reason", `String reason
    ]
;;

let dropped_to_json ({ left; why } : dropped) =
  `Assoc
    (fact_fields left
     @ [ "store", `String "dropped_memory"; "current", `Bool false; "removed_at", left_at left ]
     @ why_fields why)
;;
