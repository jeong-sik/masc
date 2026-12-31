module Absence = Radio_store.Absence
module Breaks = Radio_store.Breaks
module Database = Radio_store.Database
module Db = Addon_database
module Laws = Breaks.Laws
module Script = Radio_store.Script
module Signals = Radio_store.Signals
module Story = Radio_store.Story

open Result.Syntax

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason
let write db act = ok (Database.transaction db act)

let change db sql values =
  Alcotest.(check int) "one station record" 1
    (write db (fun writing -> Database.change writing sql values))

let on_air db =
  change db
    "INSERT INTO shifts(id, channel, slot_start, slot_end, host, status, created_at, updated_at) \
     VALUES ('active', 'main', 100, 200, 'rin', 'on_air', 101, 101)" []

let check_in db at =
  change db
    "UPDATE shifts SET breaks_delivered = breaks_delivered + 1, last_checkin_at = ?1, updated_at = ?1 \
     WHERE id = 'active'" [ Db.real at ]

let line db id programme =
  change db
    "INSERT INTO segments(id, channel, kind, status, speaker, text, audio_file, duration, \
                          programme_key, created_at, started_at, ends_at) \
     VALUES (?, 'main', 'voice', 'finished', 'rin', 'Good night', 'recording', 2, ?, 177, 178.5, 180.5)"
    [ Db.text id; Db.text programme ]

let spoken db ?(since = 180.) ?(now = 180.5) () =
  match ok (Radio_store.Shifts.find db "active") with
  | None -> Alcotest.fail "missing shift"
  | Some shift -> ok (Breaks.finished_line db shift ~programme:"show" ~since ~now)

let closing db =
  on_air db;
  line db "last" "show";
  Alcotest.(check bool) "the shift has no check-in" false (spoken db ());
  check_in db 177.;
  Alcotest.(check bool) "filing the script is not the start of the line" false (spoken db ());
  check_in db 178.5;
  Alcotest.(check bool) "ending at the cutoff is too early" false (spoken db ~since:180.5 ());
  Alcotest.(check bool) "the last sample is still ahead" false (spoken db ~now:180.25 ());
  Alcotest.(check bool) "started before the cutoff and finished just now" true (spoken db ());
  let decide ~listener ~question =
    let covered = Laws.signed_off true true (spoken db ()) listener question in
    Laws.decide true false question false false covered false in
  Alcotest.(check bool) "the station can cover the rest" true
    (decide ~listener:false ~question:false = Laws.Signed_off);
  Alcotest.(check bool) "a listener still needs a reply" true
    (decide ~listener:true ~question:false = Laws.Call_presenter);
  Alcotest.(check bool) "the conversation keeps the floor" true
    (decide ~listener:false ~question:true = Laws.In_conversation);
  change db
    "INSERT INTO panel_asks(id, thread_id, host, guest, prompt, ask_segment_id, created_at, updated_at) \
     VALUES ('ask', 'thread', 'rin', 'guest', 'Still there?', 'last', 177, 178.5)" [];
  Alcotest.(check bool) "an invitation cannot be the closing line" true
    (decide ~listener:false ~question:false = Laws.Call_presenter)

let air_bulletin writing ~piece ~at =
  Story.add writing ~channel:"main" ~kind:Story.Laws.Bulletin ~author:"desk"
    ~title:"News" ~body:"Good night" ~priority:1 ~state:Story.Laws.Aired ~piece ~at ()

let bulletins db =
  on_air db;
  check_in db 178.5;
  let bulletin id programme =
    line db id programme;
    let (_ : Story.kept) = write db (air_bulletin ~piece:id ~at:178.5) in
    Alcotest.(check bool) "the station credits this line to the newsroom" true
      (ok (Radio_store.History.duty db id) = Radio_store.History.Laws.Newsroom) in
  let read id shift =
    change db "INSERT INTO newsroom_host_reads(segment_id, shift_id) VALUES (?, ?)"
      [ Db.text id; Db.text shift ] in
  bulletin "first" "show";
  Alcotest.(check bool) "no presenter read this bulletin" false (spoken db ());
  read "first" "previous";
  bulletin "second" "previous-show";
  read "second" "active";
  Alcotest.(check bool) "the right shift and programme must meet on the same segment" false (spoken db ());
  bulletin "third" "show";
  read "third" "active";
  Alcotest.(check bool) "the current presenter read this one" true (spoken db ());
  bulletin "duplicate" "show";
  read "duplicate" "active";
  Alcotest.(check bool) "two matching rows still cover the break" true (spoken db ());
  change db "UPDATE shifts SET created_at = 178.75, updated_at = 179 WHERE id = 'active'" [];
  Alcotest.(check bool) "a later booking cannot inherit the earlier lines" false (spoken db ())

let review db =
  let copy = ok (Radio_store.Copy.of_string {|{"text":"Back to the studio"}|}) in
  let draft = write db (fun writing ->
    Script.add writing ~id:"draft" ~channel:"main" ~author:"rin" ~programme:"show" ~context:[] copy ~at:171.) in
  let check reason ~current expected =
    let status = ok (Breaks.review db ~channel:"main" ~host:"rin" ~current:(fun _ -> Ok current)
      ~playing:None ~fill:false ~awaiting:false) in
    Alcotest.(check (pair bool bool)) reason expected (status.pending, status.holds) in
  check "a draft without an invitation leaves the microphone open" ~current:true (true, false);
  let id = write db (fun writing ->
    Script.invite_the_editor writing ~installation:"station" draft ~at:172. ()) in
  check "an earlier programme cannot hold this one" ~current:false (false, false);
  check "the first attempt is still due" ~current:true (true, true);
  let sent = match ok (Script.last_message db "draft") with
    | None -> Alcotest.fail "missing review invitation"
    | Some sent -> sent in
  Alcotest.(check bool) "the sender claims the invitation" true
    (write db (fun writing -> Signals.claim writing sent.signal));
  let lost = Signals.Lost { reconnected = false; never_left = None } in
  write db (fun writing -> Signals.failed writing id lost ~at:173.);
  check "the draft remains pending after the failed attempt" ~current:true (true, false);
  let asked = write db (fun writing ->
    Radio_store.Script_verdict.ask writing draft (Radio_verdict_cases.question draft) ~at:174.) in
  let sound = write db (fun writing ->
    Database.change writing
      "INSERT INTO segments(id, channel, kind, status, duration, created_at, started_at, ends_at) \
       VALUES('song', 'main', 'track', 'playing', 180, 160, 170, 350)" []) in
  Alcotest.(check int) "a song plays" 1 sound;
  let playing = ok (Radio_store.Piece.find db "song") in
  let holds reason =
    let status = ok (Breaks.review db ~channel:"main" ~host:"rin" ~current:(fun _ -> Ok true)
      ~playing ~fill:false ~awaiting:false) in
    Alcotest.(check (pair bool bool)) reason (true, true) (status.pending, status.holds) in
  holds "a question to a patch cannot be lost";
  let _asked, approved = Radio_verdict_cases.settle db asked (Radio_verdict_cases.answer "approve") in
  Alcotest.(check bool) "only the sound is missing" true (Script.Laws.to_record approved.script);
  holds "approved words keep the turn until they are recorded"

(* Close the station after a presenter call. On reopening, both the signal
   identity and the time already spent waiting must come from its records. *)
let scope db = Absence.scope db ~channel:"main" ~host:"rin" ~programme:"show"
let waiting_since = 101.5

let interrupted_fill db =
  write db (fun writing ->
    let change sql = Database.change writing sql [] in
    let* _ = change
      "INSERT INTO segments(id, kind, status, speaker, programme_key, standby_fill, \
                            duration, created_at, started_at, ends_at, start_seq) VALUES \
       ('cover', 'voice', 'skipped', NULL, 'show', 1, 20, 98, 100, 110, 1), \
       ('report', 'voice', 'finished', 'desk', 'show', 0, 2, 105, 110, 112, 3)" in
    let* _ = air_bulletin writing ~piece:"report" ~at:110. in
    (* With 31 later starts the bulletin ends a page and the interrupted
       recording begins the next. None of the later clips has its own call. *)
    let* _ = change
      "WITH RECURSIVE later(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM later WHERE n < 31) \
       INSERT INTO segments(id, kind, status, programme_key, station_fill, duration, \
                            created_at, started_at, ends_at, start_seq) \
       SELECT 'later-' || n, 'voice', 'finished', 'show', 1, 1, 110+n, 111+n, 112+n, 3+n FROM later" in
    let* context = scope (Database.reading writing) in
    let key = Absence.key context (Absence.name context (Absence.Clip "cover")) in
    let payload =
      [ "channel", `String "main"; "host", `String "rin"; "programme_key", `String "show";
        "segment_id", `String "cover"; "reason", `String "station_fill";
        "slot_start", `Float 90.; "waiting_since", `Float waiting_since ] in
    let+ posted = Signals.post writing ~binding:Radio_store.Signal.cue Signals.Laws.Break_due
        payload ~key ~returns:(fun _ -> None) ~at:103. () in
    posted.id)

let check_reopened id db =
  let change_start sql = change db sql [] in
  let check_call label expected =
    let call = ok (Database.snapshot db (fun snapshot ->
      let* context = scope snapshot in
      Absence.recover snapshot context)) in
    let actual = Option.map (fun (call : Absence.call) -> call.id, call.since) call in
    Alcotest.(check (option (pair string (float 0.)))) label expected actual in
  let recovered = Some (id, waiting_since) in
  check_call "the bulletin took over at the cut" recovered;
  change_start "UPDATE segments SET ends_at = 109.75 WHERE id = 'cover'";
  check_call "a gap ends the wait" None;
  change_start "UPDATE segments SET ends_at = 110, standby_fill = 0, station_fill = 1 WHERE id = 'cover'";
  check_call "a skipped scheduled clip is not a standby" None;
  change_start "UPDATE segments SET standby_fill = 1, station_fill = 0 WHERE id = 'cover'";
  change_start "UPDATE segments SET speaker = 'rin' WHERE id = 'report'";
  check_call "the presenter's own voice ends the wait" None;
  change_start "UPDATE segments SET speaker = 'desk' WHERE id = 'report'";
  check_call "the original signal still exists" recovered;
  change_start
    "INSERT INTO segments(id, kind, status, programme_key, station_fill, duration, \
                          created_at, started_at, ends_at, start_seq) \
     VALUES ('intervening', 'voice', 'finished', 'show', 1, 1, 108, 109, 110, 2)";
  check_call "the bulletin explains only the immediately preceding start" None

let receive db id ~at ~receipt =
  let notice = match ok (Radio_store.Signal.find db id) with
    | None -> Alcotest.fail "missing presenter call"
    | Some notice -> notice in
  Alcotest.(check bool) "claim the call" true
    (write db (fun writing -> Signals.claim writing notice));
  Alcotest.(check bool) "record its receipt" true
    (write db (fun writing -> Signals.delivered writing id ~at ~receipt))

let binding = Radio_store.Signal.cue
let address = [ "channel", `String "main"; "host", `String "rin"; "programme_key", `String "show" ]
let gap = Absence.Gap "song"
let called_at = 120.
let sent_before_cut = 115.
let receipt_at = 122.5
let reminder_delay = 5

let post_call db anchor fields ~at =
  write db (fun writing ->
    let* context = scope (Database.reading writing) in
    let key = Absence.key context (Absence.name context anchor) in
    let+ posted = Signals.post writing ~binding Signals.Laws.Break_due
        (address @ fields) ~key ~returns:(fun _ -> None) ~at () in
    posted.id)

let song_covers_fill db =
  write db (fun writing ->
    let+ count = Database.change writing
      "INSERT INTO segments(id, kind, status, programme_key, standby_fill, duration, \
                            created_at, started_at, ends_at, start_seq) VALUES \
       ('spot', 'voice', 'finished', 'show', 1, 10, 99, 100, 110, 1), \
       ('song', 'track', 'finished', 'show', 1, 10, 109, 110, 120, 2)" [] in
    Alcotest.(check int) "a station clip followed by a song" 2 count);
  let old = post_call db (Absence.Clip "spot")
      [ "reason", `String "station_fill"; "segment_id", `String "spot" ] ~at:101. in
  receive db old ~at:102. ~receipt:"earlier";
  let cue = write db (fun writing ->
    let* context = scope (Database.reading writing) in
    let key = Absence.key context "pre_break:main:show:song" in
    let payload = address @ [ "reason", `String "pre_break"; "track_segment_id", `String "song" ] in
    let+ posted = Signals.call_in_voice writing ~binding ~channel:"main" ~host:"rin"
        payload ~key ~returns:(fun _ -> None) ~at:sent_before_cut in
    posted.id) in
  receive db cue ~at:116. ~receipt:"advance";
  let context = ok (scope db) in
  Alcotest.(check bool) "the song receipt settles the older call" true
    (Option.is_none (ok (Absence.uncovered db context old)))

let after_song db now =
  let decision, resumed = write db (fun writing ->
    let* context = scope (Database.reading writing) in
    Absence.follow writing context ~anchor:gap ~known:None ~since:(Some sent_before_cut)
      ~after_song:true ~delay:reminder_delay ~now) in
  Alcotest.(check bool) "the old call stays settled" false resumed;
  decision

let first_gap db =
  (match after_song db called_at with
   | Absence.Ask since ->
     Alcotest.(check (option (float 0.))) "retain the wait across the cut" (Some sent_before_cut) since
   | Absence.Keep _ | Absence.Remind _ | Absence.Quiet ->
     Alcotest.fail "the advance receipt cannot replace the first call after the song");
  post_call db gap [ "reason", `String "idle" ] ~at:called_at

let check_gap id db =
  let due = receipt_at +. float_of_int reminder_delay in
  let keep label now =
    match after_song db now with
    | Absence.Keep call -> Alcotest.(check string) label id call.id
    | Absence.Ask _ | Absence.Remind _ | Absence.Quiet -> Alcotest.fail label in
  keep "a restart before delivery retains the new call" (called_at +. 1.);
  receive db id ~at:receipt_at ~receipt:"after";
  keep "the delay starts at delivery" (due -. 0.25);
  match after_song db due with
  | Absence.Remind (call, notice) ->
    Alcotest.(check string) "the gap owns the reminder" id call.id;
    Alcotest.(check string) "same delivery" id notice.id;
    Alcotest.(check (option string)) "the receipt after the song" (Some "after") notice.receipt
  | Absence.Ask _ | Absence.Keep _ | Absence.Quiet ->
    Alcotest.fail "the gap receipt is due for a reminder"
