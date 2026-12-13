module Laws = Librarian_progress_laws.Molt

type growth = Laws.measurement =
  { current_bytes : int
  ; threshold_bytes : int
  }

type t = Laws.held =
  { compaction_epoch : int option
  ; growth : growth option
  }

let bottom = Laws.bottom
let is_bottom = Laws.vacant

let equal_growth a b =
  Int.equal a.current_bytes b.current_bytes && Int.equal a.threshold_bytes b.threshold_bytes
;;

let equal a b =
  Option.equal Int.equal a.compaction_epoch b.compaction_epoch
  && Option.equal equal_growth a.growth b.growth
;;

let join = Laws.join
let recover ~before ~taken ~published = Laws.recover before taken published

let leq a b = equal (join a b) b

let of_trigger = function
  | Librarian_lifecycle.Compaction_epoch_advanced { epoch_id } ->
    { bottom with compaction_epoch = Some epoch_id }
  | Librarian_lifecycle.Memory_growth_molt_requested { current_bytes; threshold_bytes } ->
    { bottom with growth = Some { current_bytes; threshold_bytes } }
;;

let offer held trigger = Laws.offer held (of_trigger trigger)
let latch held trigger = join held (of_trigger trigger)

let triggers t =
  let compaction =
    match t.compaction_epoch with
    | Some epoch_id -> [ Librarian_lifecycle.Compaction_epoch_advanced { epoch_id } ]
    | None -> []
  in
  let growth =
    match t.growth with
    | Some { current_bytes; threshold_bytes } ->
      [ Librarian_lifecycle.Memory_growth_molt_requested { current_bytes; threshold_bytes } ]
    | None -> []
  in
  compaction @ growth
;;

let primary t =
  match triggers t with
  | [] -> None
  | first :: (_ : Librarian_lifecycle.molt_trigger list) -> Some first
;;

let without_growth t = { t with growth = None }

let to_json t = `List (List.map Librarian_lifecycle.molt_trigger_to_json (triggers t))
