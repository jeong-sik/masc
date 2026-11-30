module By_id = Map.Make (String)

type counter =
  { inserted : int
  ; retracted : int
  ; removed_otherwise : int
  ; last_retracted_at : float option
  }

type removal_kind =
  | Retraction
  | Other_removal

type t =
  { through_seq : int
  ; lower_bound : bool
  ; by_id : counter By_id.t
  }

let has_exact_coverage t ~through_seq = not t.lower_bound && t.through_seq >= through_seq
let mark_lower_bound t = { t with lower_bound = true }

let zero = { inserted = 0; retracted = 0; removed_otherwise = 0; last_retracted_at = None }
let empty = { through_seq = 0; lower_bound = false; by_id = By_id.empty }

let equal_counter a b =
  Int.equal a.inserted b.inserted
  && Int.equal a.retracted b.retracted
  && Int.equal a.removed_otherwise b.removed_otherwise
  && Option.equal Float.equal a.last_retracted_at b.last_retracted_at
;;

let equal a b =
  Int.equal a.through_seq b.through_seq
  && Bool.equal a.lower_bound b.lower_bound
  && By_id.equal equal_counter a.by_id b.by_id
;;

let find t id = Option.value ~default:zero (By_id.find_opt id t.by_id)
let causal_length c = c.inserted + c.retracted + c.removed_otherwise
let present c = Int.equal (causal_length c mod 2) 1

let max_time a b =
  match a, b with
  | None, other | other, None -> other
  | Some x, Some y -> Some (Float.max x y)
;;

let join_counter a b =
  { inserted = Int.max a.inserted b.inserted
  ; retracted = Int.max a.retracted b.retracted
  ; removed_otherwise = Int.max a.removed_otherwise b.removed_otherwise
  ; last_retracted_at = max_time a.last_retracted_at b.last_retracted_at
  }
;;

let join a b =
  { through_seq = Int.max a.through_seq b.through_seq
  ; lower_bound = a.lower_bound || b.lower_bound
  ; by_id = By_id.union (fun _ x y -> Some (join_counter x y)) a.by_id b.by_id
  }
;;

let update t id f = { t with by_id = By_id.add id (f (find t id)) t.by_id }

let count_removal ~at t (id, kind) =
  update t id (fun c ->
    match kind with
    | Retraction ->
      { c with retracted = c.retracted + 1; last_retracted_at = max_time c.last_retracted_at (Some at) }
    | Other_removal -> { c with removed_otherwise = c.removed_otherwise + 1 })
;;

module Ids = Set.Make (String)

let record_commit t ~seq ~at ~added ~removed =
  let t =
    Ids.fold
      (fun id t -> update t id (fun c -> { c with inserted = c.inserted + 1 }))
      (Ids.of_list added)
      t
  in
  let t = List.fold_left (count_removal ~at) t removed in
  { t with through_seq = Int.max t.through_seq seq }
;;

let seed_from_removals t removals =
  let t = List.fold_left (fun t (id, kind, at) -> count_removal ~at t (id, kind)) t removals in
  mark_lower_bound t
;;

let header_tag = "librarian.id_counts.v1"
let row_tag = "librarian.id_count.v1"

let header_json t = `List [ `String header_tag; `Int t.through_seq; `Bool t.lower_bound ]

let time_json = function
  | Some at -> `Float at
  | None -> `Null
;;

let rows_json t =
  By_id.bindings t.by_id
  |> List.map (fun (id, c) ->
    `List
      [ `String row_tag
      ; `String id
      ; `Int c.inserted
      ; `Int c.retracted
      ; `Int c.removed_otherwise
      ; time_json c.last_retracted_at
      ])
;;

type row =
  | Header of t
  | Id_row of t

let time_of_json = function
  | `Null -> Some None
  | `Float at when Float.is_finite at -> Some (Some at)
  | `Int at -> Some (Some (Float.of_int at))
  | `Float _ | `Bool _ | `Intlit _ | `List _ | `Assoc _ | `String _ -> None
;;

let row_of_json = function
  | `List [ `String tag; `Int through_seq; `Bool lower_bound ]
    when String.equal tag header_tag && through_seq >= 0 ->
    Some (Header { empty with through_seq; lower_bound })
  | `List [ `String tag; `String id; `Int inserted; `Int retracted; `Int removed_otherwise; time ]
    when String.equal tag row_tag
         && (not (String.equal id ""))
         && inserted >= 0
         && retracted >= 0
         && removed_otherwise >= 0 ->
    (match time_of_json time with
     | Some last_retracted_at ->
       (match retracted, last_retracted_at with
        | 0, Some _ -> None
        | (_ : int), (Some _ | None) ->
          Some
            (Id_row
               { empty with
                 by_id =
                   By_id.singleton id { inserted; retracted; removed_otherwise; last_retracted_at }
               }))
     | None -> None)
  | `List _ | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> None
;;
