module Delivery = Radio_store.Break_delivery
module Piece = Radio_store.Piece
module Presenters = Radio_store.Presenters
module Recipients = Radio_store.Recipients
module Signal = Radio_store.Signal

open Result.Syntax
open Radio_break_cases

let station () = Radio_recipient_cases.station ~next:"sangsu" ~elsewhere:"desk"
let channel = "main"
let host = "rin"
let first = "opening-clip"
let second = "following-clip"

let post db programme clip kind key extra at =
  let fields =
    [ "channel", `String channel; "host", `String host; "programme_key", `String programme;
      "reason", `String "station_fill"; "segment_id", `String clip ] in
  write db (fun writer ->
    let+ notice = Signals.post writer ~binding kind (fields @ extra) ~key
        ~returns:(fun _ -> None) ~at () in
    notice.id)

let call db programme clip at =
  let scope = ok (Absence.scope db ~channel ~host ~programme) in
  let key = Absence.key scope (Absence.name scope (Absence.Clip clip)) in
  post db programme clip Signals.Laws.Break_due key [] at

let prepare db =
  let config = station () in
  let main = Radio_recipient_cases.main config in
  let place, _ = write db (fun writer -> Presenters.enter writer config main ~now:100.) in
  let programme = match ok (Presenters.key place) with
    | Some key -> key
    | None -> Alcotest.fail "no programme on air" in
  let original = call db programme first 101. in
  receive db original ~at:102. ~receipt:"first call heard";
  (* The two actual starts belong to one uninterrupted station break. *)
  let rows = write db (fun writer ->
    Database.change writer
      "INSERT INTO segments(id, kind, status, programme_key, station_fill, duration, \
                            created_at, started_at, ends_at, start_seq) VALUES \
       (?1, 'voice', 'finished', ?3, 1, 60, 99, 100, 160, 1), \
       (?2, 'voice', 'playing', ?3, 1, 60, 159, 160, 220, 2)"
      [ Db.text first; Db.text second; Db.text programme ]) in
  Alcotest.(check int) "both starts recorded" 2 rows;
  let reminder = post db programme second Signals.Laws.Break_reminder
      (Absence.reminder_key original) [ "fill_call_id", `String original ] 180. in
  programme, reminder

let recheck (programme, reminder) db =
  let station = station () in
  let main = Radio_recipient_cases.main station in
  let floor : Delivery.floor =
    { quiet = false; stopped = false; stage = false; question = false; closing = false; queued = false } in
  let sound (line : Piece.kept) =
    Alcotest.(check string) "the second clip is on air" second line.piece.pc_id;
    Ok (true, true) in
  let check label expected at =
    let result = Database.snapshot db (fun snapshot ->
      let* place = Presenters.now snapshot station main ~at in
      let* programme = Presenters.key place in
      let* playing = Piece.playing snapshot ~channel in
      let* notice = Signal.find snapshot reminder in
      match notice with
      | None -> Error "the reminder disappeared on reopening"
      | Some kept ->
        let context : Radio_store.Clock.context = { station; place; programme; playing; at } in
        Delivery.check snapshot context kept ~floor ~outputs:[ binding ] ~sound
          ~last:(fun () -> Error "the second clip is missing")) in
    Radio_assignment_cases.decision label expected result in
  check "the same break continues on a later clip" Recipients.Deliver 181.;
  check "at the cut the reminder waits" Recipients.Wait 220.;
  let replacement = call db programme second 221. in
  receive db replacement ~at:222. ~receipt:"new call heard";
  check "a different call owns the break" Recipients.Retire 223.
