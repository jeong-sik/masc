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
module Dispatch = Librarian_progress_laws.Dispatch
type dispatch = Dispatch.phase = Before_follow | Followed

let recover phase ~before ~taken ~published = Dispatch.pending phase before taken published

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

module Schedule = Librarian_progress_laws.Schedule

let trigger : Schedule.reason -> Librarian_lifecycle.molt_trigger = function
  | Epoch epoch_id -> Compaction_epoch_advanced { epoch_id }
  | Growth_request { current_bytes; threshold_bytes } ->
    Memory_growth_molt_requested { current_bytes; threshold_bytes }
;;

let primary t = Option.map trigger (Schedule.primary t)

type 'lane plan =
  | Hold of t
  | Launch of 'lane * Librarian_lifecycle.molt_trigger

let schedule ~needed lane held =
  match Schedule.schedule needed lane held with
  | Hold pending -> Hold pending
  | Launch (declared, reason) -> Launch (declared, trigger reason)
;;

let without_growth t = { t with growth = None }

let to_json t = `List (List.map Librarian_lifecycle.molt_trigger_to_json (triggers t))

module Mailbox = struct
  module Handoff = Librarian_progress_laws.Handoff

  type mailbox = Handoff.slot Atomic.t

  let create pending =
    let slot, wake = Handoff.seed pending in
    Atomic.make slot, wake
  ;;

  let send mailbox trigger =
    let incoming = of_trigger trigger in
    let rec retry () =
      let before = Atomic.get mailbox in
      match Handoff.send before incoming with
      | None -> None
      | Some (next, wake) ->
        if Atomic.compare_and_set mailbox before next then Some wake else retry ()
    in
    retry ()
  ;;

  let rec take mailbox =
    let before = Atomic.get mailbox in
    let next, taken = Handoff.take before in
    if Atomic.compare_and_set mailbox before next then taken else take mailbox
  ;;

  let rec seal mailbox ~pending =
    let before = Atomic.get mailbox in
    let next = Handoff.seal pending before in
    if not (Atomic.compare_and_set mailbox before next) then seal mailbox ~pending
  ;;

  let sealed mailbox =
    match Atomic.get mailbox with Handoff.Receiving _ -> false | Sealed _ -> true
  ;;

  let carry mailbox = Handoff.carry (Atomic.get mailbox)
end
;;
