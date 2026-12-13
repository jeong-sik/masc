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
let causal_length c =
  let add x y = if y > Int.max_int - x then Int.max_int else x + y in
  add c.inserted (add c.retracted c.removed_otherwise)
;;

let present c = (c.inserted lxor c.retracted lxor c.removed_otherwise) land 1 = 1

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

module Counters = Librarian_observation_laws.Counters

let increment t id current value replace =
  let next, lower_bound = Counters.increment Int.max_int value t.lower_bound in
  { t with lower_bound; by_id = By_id.add id (replace current next) t.by_id }
;;

let count_removal ~at t (id, kind) =
  let c = find t id in
  match kind with
  | Retraction ->
    increment t id c c.retracted (fun c retracted ->
      { c with retracted; last_retracted_at = max_time c.last_retracted_at (Some at) })
  | Other_removal ->
    increment t id c c.removed_otherwise (fun c removed_otherwise -> { c with removed_otherwise })
;;

module Ids = Set.Make (String)

let record_commit t ~seq ~at ~added ~removed =
  let t =
    Ids.fold
      (fun id t ->
        let c = find t id in
        increment t id c c.inserted (fun c inserted -> { c with inserted }))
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

let sealed_tag = "librarian.id_counts.v2"
let legacy_header t = `List [ `String header_tag; `Int t.through_seq; `Bool t.lower_bound ]

let time_json = function
  | Some at -> `Float at
  | None -> `Null
;;

let row_json id c =
  `List
    [ `String row_tag
    ; `String id
    ; `Int c.inserted
    ; `Int c.retracted
    ; `Int c.removed_otherwise
    ; time_json c.last_retracted_at
    ]
;;

let rows_json t = By_id.bindings t.by_id |> List.map (fun (id, c) -> row_json id c)

(* Hash the canonical map, including the exact frontier and lower-bound
   bit. The physical count separately catches repeated identical rows. *)
let digest t =
  Agent_core_sha256.digesti_string (fun feed ->
    let add json = feed (Yojson.Safe.to_string json); feed "\n" in
    add (legacy_header t);
    By_id.iter (fun id c -> add (row_json id c)) t.by_id)
  |> Agent_core_sha256.to_hex
;;

let header_json t =
  if t.through_seq = 0 && t.lower_bound then legacy_header t
  else `List [ `String sealed_tag; `Int t.through_seq; `Bool t.lower_bound;
               `Int (By_id.cardinal t.by_id); `String (digest t) ]
;;

type row =
  | Header of t
  | Checked_header of t * int * string
  | Id_row of t

let time_of_json = function
  | `Null -> Some None
  | `Float at when Float.is_finite at -> Some (Some at)
  | `Int at -> Some (Some (Float.of_int at))
  | `Float _ | `Bool _ | `Intlit _ | `List _ | `Assoc _ | `String _ -> None
;;

let row_of_json = function
  | `List [ `String tag; `Int through_seq; `Bool lower_bound; `Int rows; `String digest ]
    when String.equal tag sealed_tag && through_seq >= 0 && rows >= 0 ->
    Some (Checked_header ({ empty with through_seq; lower_bound }, rows, digest))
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

type header = No_header | Old_header | Expected of int * string | Repeated

type scan = { counts : t; header : header; rows : int }

let start = { counts = empty; header = No_header; rows = 0 }

let accept scan row =
  let header counts h =
    let header = match scan.header with
      | No_header -> h
      | Old_header | Expected _ | Repeated -> Repeated
    in
    { scan with counts = join scan.counts counts; header }
  in
  match row with
  | Header counts -> header counts Old_header
  | Checked_header (counts, n, hash) -> header counts (Expected (n, hash))
  | Id_row counts -> { scan with counts = join scan.counts counts; rows = scan.rows + 1 }
;;

let legacy_frontier scan =
  match scan.header with
  | Old_header when not scan.counts.lower_bound -> Some scan.counts.through_seq
  | No_header | Old_header | Expected _ | Repeated -> None
;;

let finish scan ~seed =
  let module Recovery = Librarian_observation_laws.Recovery in
  let keys = By_id.cardinal scan.counts.by_id in
  let possible = By_id.for_all (fun _ c ->
    Recovery.possible scan.counts.through_seq c.inserted) scan.counts.by_id in
  let matches_seed () = equal (mark_lower_bound scan.counts) (seed ()) in
  let stamp : Counters.header =
    match scan.header with
    | No_header -> Missing
    | Old_header -> Legacy
    | Expected (rows, hash) ->
      Sealed (rows = scan.rows && String.equal hash (digest scan.counts))
    | Repeated -> Duplicate
  in
  (* No commit could have contributed at frontier zero. Even a
     completely missing block of rows has to agree with the sidecar. *)
  let possible =
    possible &&
    match scan.header with
    | No_header -> true
    | Old_header | Expected _ | Repeated ->
      scan.counts.through_seq > 0
      || ((scan.rows = 0 || scan.counts.lower_bound) && matches_seed ())
  in
  let witnessed = scan.header = No_header && scan.rows > 0 && matches_seed () in
  match Recovery.decide scan.rows keys possible stamp witnessed with
  | Empty -> Ok None
  | Reconstruct | Partial -> Ok (Some (mark_lower_bound scan.counts))
  | Use -> Ok (Some scan.counts)
  | Refuse -> Error ()
;;
