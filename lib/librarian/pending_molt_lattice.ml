type growth =
  { current_bytes : int
  ; threshold_bytes : int
  }

type t =
  { compaction_epoch : int option
  ; synthesis_completed : bool
  ; growth : growth option
  }

let bottom = { compaction_epoch = None; synthesis_completed = false; growth = None }

let is_bottom t =
  match t.compaction_epoch, t.synthesis_completed, t.growth with
  | None, false, None -> true
  | Some _, (true | false), (Some _ | None)
  | None, true, (Some _ | None)
  | None, false, Some _ -> false
;;

let equal_growth a b =
  Int.equal a.current_bytes b.current_bytes && Int.equal a.threshold_bytes b.threshold_bytes
;;

let equal a b =
  Option.equal Int.equal a.compaction_epoch b.compaction_epoch
  && Bool.equal a.synthesis_completed b.synthesis_completed
  && Option.equal equal_growth a.growth b.growth
;;

(* Each component is the maximum of a total order, so each join is a
   semilattice join and the product is one. *)
let join_epoch a b =
  match a, b with
  | None, other | other, None -> other
  | Some x, Some y -> Some (Int.max x y)
;;

let compare_growth a b =
  match Int.compare a.current_bytes b.current_bytes with
  | 0 -> Int.compare a.threshold_bytes b.threshold_bytes
  | order -> order
;;

let join_growth a b =
  match a, b with
  | None, other | other, None -> other
  | Some x, Some y -> if compare_growth x y >= 0 then Some x else Some y
;;

let join a b =
  { compaction_epoch = join_epoch a.compaction_epoch b.compaction_epoch
  ; synthesis_completed = a.synthesis_completed || b.synthesis_completed
  ; growth = join_growth a.growth b.growth
  }
;;

let leq a b = equal (join a b) b

let of_trigger = function
  | Librarian_lifecycle.Compaction_epoch_advanced { epoch_id } ->
    { bottom with compaction_epoch = Some epoch_id }
  | Librarian_lifecycle.Synthesis_cycle_completed -> { bottom with synthesis_completed = true }
  | Librarian_lifecycle.Memory_growth_molt_requested { current_bytes; threshold_bytes } ->
    { bottom with growth = Some { current_bytes; threshold_bytes } }
;;

let latch held trigger = join held (of_trigger trigger)

let triggers t =
  let compaction =
    match t.compaction_epoch with
    | Some epoch_id -> [ Librarian_lifecycle.Compaction_epoch_advanced { epoch_id } ]
    | None -> []
  in
  let synthesis =
    if t.synthesis_completed then [ Librarian_lifecycle.Synthesis_cycle_completed ] else []
  in
  let growth =
    match t.growth with
    | Some { current_bytes; threshold_bytes } ->
      [ Librarian_lifecycle.Memory_growth_molt_requested { current_bytes; threshold_bytes } ]
    | None -> []
  in
  compaction @ synthesis @ growth
;;

let primary t =
  match triggers t with
  | [] -> None
  | first :: (_ : Librarian_lifecycle.molt_trigger list) -> Some first
;;

let without_growth t = { t with growth = None }

let has_structural t =
  match t.compaction_epoch with
  | Some (_ : int) -> true
  | None -> t.synthesis_completed
;;

let to_json t = `List (List.map Librarian_lifecycle.molt_trigger_to_json (triggers t))
