(* Which files the station takes for its records, and what it writes itself.
   Reading what the Python station wrote is addons/tests/test_radio_store_in_ocaml.py. *)

module Channels = Radio_store.Channels
module Config = Radio_station.Config
module Database = Radio_store.Database
module Db = Addon_database
module Lineup = Radio_station.Lineup
module Stage = Radio_store.Stage

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason

let in_folder act () =
  let folder = Filename.temp_dir "radio-store" "" in
  let state = Filename.concat folder "state" in
  let file = Filename.concat state "radio.sqlite3" in
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists state then begin
        Array.iter (fun name -> Sys.remove (Filename.concat state name)) (Sys.readdir state);
        Unix.rmdir state
      end;
      Unix.rmdir folder)
    (fun () -> act ~state ~file)

let using state act =
  let db = ok (Database.open_ ~state) in
  Fun.protect ~finally:(fun () -> Database.close db) (fun () -> act db)

let change_file file sql =
  let db = Sqlite3.db_open file in
  Sqlite3.Rc.check (Sqlite3.exec db sql);
  ignore (Sqlite3.db_close db : bool)

let refused state = match Database.open_ ~state with
  | Error reason -> reason
  | Ok db -> Database.close db; Alcotest.fail "the file was taken"

let test_a_first_start ~state ~file =
  using state (fun db -> Alcotest.(check (option string)) "mode" (Some "live") (ok (Database.meta db "mode")));
  Alcotest.(check int) "only its owner" 0o600 ((Unix.stat file).st_perm land 0o777);
  using state (fun db ->
    ok (Database.transaction db (fun db -> Database.set_meta db "mode" "off")));
  using state (fun db -> Alcotest.(check (option string)) "kept" (Some "off") (ok (Database.meta db "mode")))

let test_files_of_other_stations ~state ~file =
  using state ignore;
  (* A file that has been in use since an earlier radio. *)
  change_file file "ALTER TABLE tracks ADD COLUMN old_note TEXT; CREATE TABLE old_mail(id TEXT NOT NULL)";
  using state ignore;
  change_file file "ALTER TABLE tracks ADD COLUMN must TEXT NOT NULL DEFAULT ''; DROP INDEX idx_segments_queue";
  Alcotest.(check string) "an index" "radio.sqlite3 is not of this station: idx_segments_queue is missing"
    (refused state);
  change_file file "DROP TABLE old_mail; DROP TABLE meta; CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT, who TEXT NOT NULL)";
  Alcotest.(check string) "a column" "radio.sqlite3 is not of this station: meta.value is TEXT, not TEXT NOT NULL"
    (refused state);
  change_file file "DROP TABLE meta; CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL, who TEXT NOT NULL)";
  Alcotest.(check string) "a column that a new row would leave out"
    "radio.sqlite3 is not of this station: meta.who needs a value that this station does not know" (refused state)

let journal file =
  let db = Sqlite3.db_open file in
  let mode = ok (Result.bind (Db.rows db "PRAGMA journal_mode" [] (fun row -> Db.text_at row 0)) Db.only) in
  ignore (Sqlite3.db_close db : bool);
  mode

let test_a_refused_file_stays_as_it_was ~state ~file =
  using state ignore;
  change_file file "PRAGMA journal_mode = DELETE; DROP INDEX idx_segments_queue";
  ignore (refused state : string);
  Alcotest.(check string) "its journal" "delete" (journal file)

let test_a_transaction_that_is_over ~state ~file:_ =
  using state (fun db ->
    let kept = ok (Database.transaction db Result.ok) in
    Alcotest.(check bool) "refused" true (Result.is_error (Database.set_meta kept "mode" "off"));
    Alcotest.(check (option string)) "unchanged" (Some "live") (ok (Database.meta db "mode")))

let test_nothing_of_a_failed_change_is_kept ~state ~file:_ =
  using state (fun db ->
    let failed = Database.transaction db (fun writing ->
      ok (Database.set_meta writing "mode" "off");
      Alcotest.(check (option string)) "inside" (Some "off") (ok (Database.meta db "mode"));
      Result.map ignore (Database.change writing "INSERT INTO meta(key) VALUES('half')" [])) in
    Alcotest.(check bool) "failed" true (Result.is_error failed);
    Alcotest.(check (option string)) "outside" (Some "live") (ok (Database.meta db "mode")))

let table fields = Otoml.TomlTable fields
let text value = Otoml.TomlString value
let whole value = Otoml.TomlInteger value

let station = {|
station = { timezone = "UTC" }
[[channels]]
id = "main"
name = "Main"
default_host = "rin"
shows = [ { start_hour = 0, end_hour = 12, title = "Morning", host = "sangsu" } ]
|}

let hosts db hour =
  let station = ok (Channels.on_air db (ok (Config.of_toml station))) in
  List.map (fun (channel : Config.channel) -> channel.id, Radio_schedule_laws.host_at hour channel.air) station.channels

let on_air = Alcotest.(list (pair string (option string)))

let test_added_on_the_air ~state ~file:_ =
  let pop_up =
    ok (Lineup.pop_up (table [ "id", text "night"; "name", text "Night"; "host", text "guest"; "start_hour", whole 6;
                               "panelists", Otoml.TomlArray [ text "Mina.K"; text "a" ] ])) in
  let timetable =
    ok (Lineup.timetable "main"
          [ table [ "start_hour", whole 6; "end_hour", whole 9; "title", text "Anybody" ];
            table [ "start_hour", whole 9; "end_hour", whole 10; "title", text "A book"; "format", text "reading" ] ]) in
  using state (fun db ->
    let write act = ok (Database.transaction db act) in
    Alcotest.check on_air "as in the file" [ "main", Some "sangsu" ] (hosts db 6);
    write (fun writing -> Channels.open_pop_up writing pop_up ~at:1.5);
    write (fun writing -> Channels.set_timetable writing "main" timetable ~at:1.5);
    Alcotest.check on_air "06:00" [ "main", Some "rin"; "night", Some "guest" ] (hosts db 6);
    Alcotest.check on_air "09:00" [ "main", None; "night", Some "guest" ] (hosts db 9);
    Alcotest.check on_air "05:00" [ "main", Some "rin"; "night", None ] (hosts db 5);
    Alcotest.(check (list string)) "as Python writes it" [ {|["Mina.K", "a"]|} ]
      (ok (Database.rows db "SELECT panelists_json FROM dynamic_channels" [] (fun row -> Db.text_at row 0)));
    write (fun writing -> Channels.set_timetable writing "night" timetable ~at:2.);
    Alcotest.(check bool) "closed" true (write (fun writing -> Channels.close_pop_up writing "night"));
    Alcotest.(check bool) "closed before" false (write (fun writing -> Channels.close_pop_up writing "night"));
    Alcotest.(check (list string)) "its timetable went with it" [ "main" ]
      (List.map fst (ok (Channels.timetables db)));
    Alcotest.(check int) "two programmes" 2 (write (fun writing -> Channels.clear_timetable writing "main"));
    Alcotest.check on_air "as in the file again" [ "main", Some "sangsu" ] (hosts db 6))

let publish_handover db ~outputs ~returns ~at =
  let module Presenters = Radio_store.Presenters in
  let station = ok (Config.of_toml {|
station = { timezone = "UTC", handover_seconds = 60 }
[[channels]]
id = "main"
name = "Main"
shows = [
  { start_hour = 0, end_hour = 1, title = "First", host = "rin" },
  { start_hour = 1, end_hour = 2, title = "Second", host = "sangsu" },
]
|}) in
  let channel = match station.channels with
    | [ one ] -> one
    | [] | _ :: _ :: _ -> Alcotest.fail "expected one channel" in
  ok (Database.transaction db (fun writing ->
    let open Result.Syntax in
    let* place, _ = Presenters.enter writing station channel ~now:at in
    let* programme = Presenters.key place in
    let context : Radio_store.Clock.context = { station; place; programme; playing = None; at } in
    Radio_store.Cues.publish writing context ~current:true ~outputs ~returns))

let test_preemption phase ~state ~file:_ =
  let module Signal = Radio_store.Signal in
  let module Signals = Radio_store.Signals in
  let mic = ok (Radio_station.Text.port "mic" "sangsu") in
  let back = ok (Radio_station.Text.port "return" "sangsu") in
  let returns line = if String.equal line mic then Some back else None in
  let publish db at = publish_handover db ~outputs:[mic; back] ~returns ~at in
  let write db act = ok (Database.transaction db act) in
  let find db id = match ok (Signal.find db id) with
    | Some kept -> kept
    | None -> Alcotest.fail "the preparation disappeared" in
  let at = 3600. -. 30. in
  let id = using state (fun db ->
    Alcotest.(check bool) "the clock announces the next presenter" true (publish db at);
    let due = ok (Signals.due db ~busy:[] ~early:false ~most:5 ~now:at) in
    let first = match List.filter (fun kept -> String.equal (Signal.line kept) back) due with
      | [first] -> first
      | [] | _ :: _ :: _ -> Alcotest.fail "expected one preparation on the private line" in
    Alcotest.(check bool) "not sent yet" true first.signal.sg_unsent;
    let interrupt seen = write db (fun w -> Signals.interrupt w seen Preempted) in
    (match phase with
     | `Before_claim ->
       Alcotest.(check bool) "cancel before reservation" true (interrupt first);
       Alcotest.(check bool) "the sender cannot claim it" false (write db (fun w -> Signals.claim w first))
     | `After_loss ->
       Alcotest.(check bool) "reserve the call" true (write db (fun w -> Signals.claim w first));
       let lost = Signals.Lost { reconnected = false; never_left = None } in
       write db (fun w -> Signals.failed w first.id lost ~at);
       let retry = find db first.id in
       Alcotest.(check bool) "an old flight cannot stop the retry" false (interrupt first);
       Alcotest.(check bool) "the retry still waits" true (Signal.Laws.waits (find db first.id).signal);
       Alcotest.(check bool) "cancel the retry before its claim" true (interrupt retry));
    first.id) in
  using state (fun db ->
    ignore (publish db (at +. 5.) : bool);
    let current = find db id in
    let possible = phase = `After_loss in
    Alcotest.(check bool) "the clock cannot requeue it" false (ok (Signals.needed db id));
    Alcotest.(check bool) "no retry after reopening" false (Signal.Laws.waits current.signal);
    Alcotest.(check bool) "earlier attempts still count" (not possible) current.signal.sg_unsent;
    Alcotest.(check int) "cancellation is not an attempt" (if possible then 1 else 0) current.signal.sg_attempts;
    Alcotest.(check bool) "only a possible delivery can settle" possible
      (write db (fun w -> Signals.delivered w id ~receipt:"arrived" ~at:(at +. 6.))))

let test_calendar_receipt ~state ~file:_ =
  let module Signal = Radio_store.Signal in
  let module Signals = Radio_store.Signals in
  let binding = ok (Radio_station.Text.port "desk" "rin") in
  let reason = "calendar_review" in
  let coalesce = reason ^ ":main" in
  let write db act = ok (Database.transaction db act) in
  let post db edition key at =
    let payload = [
      "source", `String "editorial"; "channel", `String "main"; "recipient", `String "rin";
      "reason", `String reason; "edition", `String edition; "items", `Null;
      "tools", `List [`String "radio_status"; `String "radio_newsroom"];
    ] in
    let sent = write db (fun w -> Signals.post w ~binding Signal.Laws.Newsroom_brief payload
        ~key:(coalesce ^ ":" ^ key) ~coalesce ~again:true ~returns:(fun _ -> None) ~at ()) in
    Radio_newsroom_cases.read db sent.id in
  let claim db notice =
    Alcotest.(check bool) "claimed for delivery" true (write db (fun w -> Signals.claim w notice)) in
  let receipt db id at =
    write db (fun w -> Signals.delivered w id ~receipt:("received-" ^ id) ~at) in
  let latest db =
    match ok (Signal.last_receipt db ~binding ~coalesce) with
    | None -> None
    | Some notice -> Signal.text_in notice.payload "edition" in
  let received_at = 14. in
  let b, c = using state (fun db ->
    let a = post db "A" "A" 10. in
    claim db a;
    Alcotest.(check bool) "first delivery" true (receipt db a.id 11.);
    let b = post db "B" ("B:" ^ a.id) 12. in
    claim db b;
    let c = post db "C" ("C:" ^ a.id) 13. in
    Alcotest.(check (option string)) "a queued replacement is not a receipt" (Some "A") (latest db);
    Alcotest.(check (option string)) "B has been replaced" (Some Signal.superseded)
      (Radio_newsroom_cases.read db b.id).stopped;
    Alcotest.(check bool) "the editor received B while C was waiting" true (receipt db b.id received_at);
    b.id, c.id) in
  using state (fun db ->
    Alcotest.(check (option string)) "the editor last received B" (Some "B") (latest db);
    Alcotest.(check bool) "the same receipt cannot settle twice" false (receipt db b 15.));
  using state (fun db ->
    Alcotest.(check (option (float 0.))) "a retry keeps the original delivery time" (Some received_at)
      (Radio_newsroom_cases.read db b).delivered_at;
    Alcotest.(check bool) "C still awaits its own check" true
      (Signal.Laws.waits (Radio_newsroom_cases.read db c).signal))

let previous_show (opening : Radio_store.Signal.kept) =
  match List.assoc_opt "previous_show_handover" opening.payload with
  | Some (`Assoc history) -> history
  | None | Some (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) ->
    Alcotest.fail "the first request lost the handover"

let test_interrupted_handover status ~state ~file:_ =
  let module Signal = Radio_store.Signal in
  using state (fun db ->
    ignore (ok (Database.transaction db (fun writing ->
      Database.change writing
        "INSERT INTO segments(id, channel, kind, status, speaker, text, audio_file, duration, created_at, started_at, ends_at) \
         VALUES ('older', 'main', 'voice', 'finished', 'older', 'Earlier', 'first', 2, 3200, 3200, 3202), \
                ('prior', 'main', 'voice', ?, 'rin', 'Cut short', 'last', 59.42, 3300, 3591.654, 3600)"
        [ Db.text status ])) : int);
    let at = 3600. in
    Alcotest.(check bool) "publish the opening" true
      (publish_handover db ~outputs:[ Signal.cue ] ~returns:(fun _ -> None) ~at);
    let due = ok (Radio_store.Signals.due db ~busy:[] ~early:false ~most:3 ~now:at) in
    match due with
    | [ notice ] ->
      let history = previous_show notice in
      Alcotest.(check (option string)) "last presenter" (Some "rin") (Signal.text_in history "previous_host");
      Alcotest.(check bool) "no signed-off words" true (List.assoc_opt "closing_words" history = Some `Null)
    | [] | _ :: _ :: _ -> Alcotest.fail "expected the incoming presenter's cue")

let test_station_handover kind ~state ~file:_ =
  let module Signal = Radio_store.Signal in
  using state (fun db ->
    ignore (ok (Database.transaction db (fun writing ->
      Database.change writing
        "INSERT INTO segments(id, channel, kind, status, speaker, text, title, audio_file, duration, created_at, started_at, ends_at) \
         VALUES ('old', 'main', 'voice', 'finished', 'rin', 'Old words', NULL, 'old', 10, 86000, 86000, 86010), \
                ('old_song', 'main', 'track', 'finished', 'rin', NULL, 'Old song', NULL, 10, 86100, 86100, 86110), \
                ('first', 'main', ?, 'finished', 'station', 'ID', 'New slot', 'clip', 10, 86400, 86400, 86410)"
        [ Db.text kind ])) : int);
    let at = 90000. in
    Alcotest.(check bool) "publish the opening" true
      (publish_handover db ~outputs:[ Signal.cue ] ~returns:(fun _ -> None) ~at);
    match ok (Radio_store.Signals.due db ~busy:[] ~early:false ~most:3 ~now:at) with
    | [ notice ] when String.equal kind "track" ->
      let history = previous_show notice in
      Alcotest.(check (option string)) "the track at midnight" (Some "New slot")
        (Signal.text_in history "last_track");
      List.iter (fun field ->
        Alcotest.(check bool) field true (List.assoc_opt field history = Some `Null))
        [ "previous_host"; "previous_host_name"; "closing_words" ]
    | [ notice ] ->
      Alcotest.(check bool) "an ID cannot bring back either" true
        (List.assoc_opt "previous_show_handover" notice.payload = Some `Null)
    | [] | _ :: _ :: _ -> Alcotest.fail "expected the incoming presenter's cue")

let test_late_handover ~state ~file:_ =
  let module Signal = Radio_store.Signal in
  let module Signals = Radio_store.Signals in
  let write db act = ok (Database.transaction db act) in
  let publish = publish_handover ~returns:(fun _ -> None) in
  let due db now = ok (Signals.due db ~busy:[] ~early:false ~most:3 ~now) in
  let deliver db (notice : Signal.kept) receipt at =
    let claim () = write db (fun writing -> Signals.claim writing notice) in
    let acknowledge receipt = write db (fun writing -> Signals.delivered writing notice.id ~receipt ~at) in
    Alcotest.(check bool) "sender claims the waiting cue" true (claim ());
    Alcotest.(check bool) "first receipt counts" true (acknowledge receipt);
    Alcotest.(check bool) "a stale sender cannot claim it again" false (claim ());
    Alcotest.(check bool) "a second receipt cannot replace the first" false (acknowledge "duplicate") in
  let words = String.concat "" (List.init 118 (fun _ -> "봄🌱")) ^ "잘자요🌙" in
  let closing_time = 2. *. 3600. in
  let late = closing_time -. 10. in
  using state (fun db ->
    ignore (write db (fun writing ->
      Database.change writing
        "INSERT INTO segments(id, channel, kind, status, speaker, text, audio_file, duration, created_at, started_at, ends_at) \
         VALUES ('prior', 'main', 'voice', 'finished', 'rin', ?, 'prior', 2, 3595, 3597, 3599)"
        [ Db.text ("첫 인사. " ^ words) ]) : int);
    Alcotest.(check bool) "a late first tick wakes the sender" true
      (publish db ~outputs:[ Signal.cue ] ~at:late));
  (* Restart before sending. A newly connected microphone must not
     create a second copy of either request on another line. *)
  let outputs = [ ok (Radio_station.Text.port "mic" "sangsu") ] in
  let opening, closing = using state (fun db ->
    let at = late +. 1. in
    match due db at with
    | [ opening; closing ] ->
      Alcotest.(check bool) "handover goes first" true (opening.signal.sg_call.cl_kind = Signal.Laws.Shift_start);
      Alcotest.(check bool) "closing also waits" true (closing.signal.sg_call.cl_kind = Signal.Laws.Shift_closing);
      let history = previous_show opening in
      Alcotest.(check (option string)) "the previous host" (Some "rin") (Signal.text_in history "previous_host");
      Alcotest.(check (option string)) "the last words" (Some words) (Signal.text_in history "closing_words");
      Alcotest.(check bool) "the closing does not repeat it" false
        (List.mem_assoc "previous_show_handover" closing.payload);
      Alcotest.(check bool) "replaying the tick leaves the pending requests alone" false
        (publish db ~outputs ~at);
      Alcotest.(check (list string)) "the waiting requests keep their identities"
        [ opening.id; closing.id ] (List.map (fun (row : Signal.kept) -> row.id) (due db at));
      deliver db opening "opened" at;
      opening, closing
    | [] | [ _ ] | _ :: _ :: _ :: _ -> Alcotest.fail "opening and closing must both survive commit") in
  using state (fun db ->
    let at = late +. 2. in
    Alcotest.(check bool) "restarting after the first receipt adds nothing" false (publish db ~outputs ~at);
    match due db at with
    | [ waiting ] ->
      Alcotest.(check string) "only the original closing remains" closing.id waiting.id;
      deliver db waiting "closed" at
    | [] | _ :: _ :: _ -> Alcotest.fail "expected the closing alone");
  using state (fun db ->
    let at = late +. 3. in
    Alcotest.(check bool) "both receipts survive another tick" false (publish db ~outputs ~at);
    Alcotest.(check bool) "nothing remains to send" true (List.is_empty (due db at));
    let receipt id = Option.bind (ok (Signal.find db id)) (fun row -> row.receipt) in
    Alcotest.(check (option string)) "opening receipt" (Some "opened") (receipt opening.id);
    Alcotest.(check (option string)) "closing receipt" (Some "closed") (receipt closing.id))

let test_interrupted_fill ~state ~file:_ =
  let posted = using state Radio_break_cases.interrupted_fill in
  using state (Radio_break_cases.check_reopened posted)

let test_reopened_song_gap ~state ~file:_ =
  using state Radio_break_cases.song_covers_fill;
  let posted = using state Radio_break_cases.first_gap in
  using state (Radio_break_cases.check_gap posted)

let test_break_reminder ~state ~file:_ =
  let posted = using state Radio_break_delivery_cases.prepare in
  using state (Radio_break_delivery_cases.recheck posted)

let test_standby_after_restart ~state ~file:_ =
  let ids = using state Radio_relief_cases.reserve in
  using state (Radio_relief_cases.after_restart ids)

let test_relief_history db =
  let module Air = Radio_aircheck_cases in
  let module Standby = Radio_store.Standby in
  let module Field = Radio_store.Fields in
  let station = ok (Config.of_toml Radio_relief_cases.settings) in
  let ctx = Radio_assignment_cases.context db station 120. in
  let programme = Radio_desk_fixture.require "programme" ctx.programme in
  let slot = ctx.place.on_air in
  let invite slot_start at = Radio_desk_fixture.write db (fun writer ->
    Standby.offer writer ~channel:"main" ~slot_start ~primary:Air.host ~relief:"park"
      ~programme:ctx.programme ~expires_at:150. ~at) in
  let cover seq slot_start words duration =
    let at = 100. +. float_of_int seq in
    let offer = invite slot_start (at -. 1.) in
    Air.line db programme seq;
    Air.change db "UPDATE segments SET speaker='park',text=?,duration=? WHERE id=?"
      [ Db.text words; Db.real duration; Db.text (Air.id seq) ];
    Alcotest.(check bool) "the substitute accepted" true (Radio_desk_fixture.write db (fun writer ->
      Standby.settle writer offer.id (Standby.Covered (Air.id seq)) ~at)) in
  Air.line db programme 1;
  cover 2 slot.starts "complete" 1.;
  cover 3 slot.ends "accepted for a different slot" 1.;
  (* Each recording played for one second, even the last, two-second take. *)
  cover 4 slot.starts "cut short" 2.;
  let pending = invite slot.starts 110. in
  let read actor = ok (Database.snapshot db (fun reading ->
    Radio_store.Aircheck.for_relief reading ctx ~current:true ~actor ~history:true
      ~busy:(fun _ -> Ok false) ~closing:(fun () -> Ok false) ~room:(fun () -> Ok true) pending.id)) in
  let check host_ended spoke =
    let _, fields = Radio_desk_fixture.require "missing invitation" (read (Some "park")) in
    let ended = Field.as_object (Field.need Field.as_real "ended_at") in
    Alcotest.(check (float 0.)) "last complete presenter turn" host_ended
      (Air.field ended "last_host_line" (`Assoc fields));
    let previous = Air.field (Field.as_object Result.ok) "previous_relief" (`Assoc fields) in
    Alcotest.(check string) "only the complete turn accepted for this slot" "complete"
      (ok (Field.need Field.as_text "text" previous));
    Alcotest.(check bool) "the presenter spoke after the accepted turn" spoke
      (ok (Field.need Field.as_choice "primary_spoke_since" previous)) in
  check 102. false;
  Air.line db programme 5;
  check 106. true;
  let _, public = Radio_desk_fixture.require "operator sees the offer" (read None) in
  Alcotest.(check bool) "no private history for the operator" true (List.is_empty public);
  Alcotest.(check bool) "not invited" true (Option.is_none (read (Some "lee")))

let test_recipient_after_restart ~state ~file:_ =
  let id = using state Radio_recipient_cases.preparation in
  using state (Radio_recipient_cases.recheck id)

let test_listener_reply ~state ~file:_ =
  let module Requests = Radio_store.Requests in
  let module Command = Radio_store.Command in
  let station = ok (Config.of_toml station) in
  using state (fun db ->
    let new_request () =
      Radio_assignment_cases.new_request db ~channel:"main" ~listener:"reader" ~query:"A song?" ~at:1.
    in
    let read id =
      match ok (Requests.find db id) with
      | Some kept -> kept
      | None -> Alcotest.fail "the request disappeared"
    in
    let effects = ref 0 in
    let answer ?(fits = Fun.const true) id ~by ~at =
      let args = `Assoc [ "request_id", `String id; "status", `String "replied" ] in
      match Requests.reply args with
      | Ok reply -> Requests.invoke db ~load:(fun () -> Ok station) ~by ~now:(fun () -> at) ~fits
          ~mark_effect:(fun () -> incr effects) reply
      | Error _ -> Alcotest.fail "the reply input was rejected"
    in
    let refused label expected = function
      | Error (Command.Refused { code; _ }) -> Alcotest.(check string) label expected code
      | Error (Command.Failed reason) -> Alcotest.fail reason
      | Ok _ -> Alcotest.failf "%s: the reply was accepted" label
    in
    let accepted = function
      | Ok _ -> ()
      | Error (Command.Refused { code; reason }) -> Alcotest.failf "%s: %s" code reason
      | Error (Command.Failed reason) -> Alcotest.fail reason
    in
    let id = new_request () in
    refused "a stranger is outside the roster" "unauthorized_participant"
      (answer id ~by:(Some "stranger") ~at:3600.);
    refused "the default host is off air" "refused" (answer id ~by:(Some "rin") ~at:3600.);
    Alcotest.(check int) "neither refusal marks an effect" 0 !effects;
    let fits page =
      Alcotest.(check string) "the reply names the actual channel" "main"
        Yojson.Safe.Util.(page |> member "channel" |> to_string);
      false in
    refused "the complete acknowledgement must fit" "response_too_large"
      (answer ~fits id ~by:None ~at:3600.);
    Alcotest.(check int) "an unreportable change never begins" 0 !effects;
    Alcotest.(check string) "the request is still pending" "pending"
      (Requests.state_to_string (read id).request.rq_state);
    Alcotest.(check (option string)) "nobody handled the refused request" None (read id).handled_by;
    accepted (answer id ~by:(Some "sangsu") ~at:3600.);
    accepted (answer id ~by:None ~at:3601.);
    let kept = read id in
    Alcotest.(check string) "the reply is stored" "replied"
      (Requests.state_to_string kept.request.rq_state);
    Alcotest.(check (option string)) "a repeat preserves the first presenter" (Some "sangsu") kept.handled_by;
    Alcotest.(check (float 0.)) "a repeat preserves the first write time" 3600. kept.updated_at;
    Alcotest.(check int) "only the first reply marks an effect" 1 !effects;
    let queued = new_request () in
    ok (Database.transaction db (fun writing ->
      ok (Database.change writing
        "INSERT INTO segments(id, kind, status, duration, created_at) VALUES ('queued-reply', 'voice', 'queued', 2, 1)"
        []) |> ignore;
      Result.map ignore (Database.change writing
        "UPDATE listener_requests SET reply_segment_id = 'queued-reply' WHERE id = ?" [ Db.text queued ])));
    refused "a queued reply cannot be replaced" "already_handled"
      (answer queued ~by:(Some "sangsu") ~at:3602.);
    let kept = read queued in
    Alcotest.(check string) "a queued reply is still pending" "pending"
      (Requests.state_to_string kept.request.rq_state);
    Alcotest.(check (option string)) "the queued segment is retained" (Some "queued-reply") kept.request.rq_reply;
    Alcotest.(check int) "the queued refusal marks no effect" 1 !effects)

let test_listener_receipt ~state ~file:_ =
  let module Requests = Radio_store.Requests in
  let submit db ~accepting hex query at =
    let submission = ok (Requests.submission (String.make 32 hex)) in
    ok (Database.transaction db (fun writing ->
      Requests.add writing ~channel:"main" ~listener:"reader" ~query ~note:"" ~submission ~accepting ~at ())) in
  let query = "A song?" in
  let first = using state (fun db ->
    match submit db ~accepting:true 'a' query 1. with
    | Requests.Added kept -> kept
    | Requests.Full | Requests.Repeated _ | Requests.Submission_mismatch | Requests.Closed ->
      Alcotest.fail "the first request should have been admitted") in
  using state (fun db ->
    let again = submit db ~accepting:false 'a' query 2. in
    Alcotest.(check bool) "a restart and a closed inbox preserve the first receipt" true
      (again = Requests.Repeated first);
    Alcotest.(check bool) "the old number cannot change the request" true
      (submit db ~accepting:true 'a' "Another" 3. = Requests.Submission_mismatch);
    Alcotest.(check bool) "a new number cannot bypass closure" true
      (submit db ~accepting:false 'b' query 4. = Requests.Closed);
    match submit db ~accepting:true 'b' query 5. with
    | Requests.Added kept ->
      Alcotest.(check bool) "the same words can start a new request" false (String.equal kept.id first.id)
    | Requests.Full | Requests.Repeated _ | Requests.Submission_mismatch | Requests.Closed ->
      Alcotest.fail "the listener should be able to ask twice")

let test_latest_song db =
  let module Field = Radio_store.Fields in
  (* The first row admitted is the last cut on the first page. Both
     complete tracks have larger row ids, in reverse playout order. *)
  let cuts = 32 in
  ok (Database.transaction db (fun writing ->
    let open Result.Syntax in
    let* _ = Database.change writing
      {|WITH RECURSIVE queue(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM queue WHERE n < ?)
        INSERT INTO segments(id,kind,status,duration,created_at,started_at,ends_at,start_seq)
        SELECT printf('%064x',n),'track','finished',10,n,110,
               CASE WHEN n IN (2,3) THEN 120 ELSE 119 END,
               CASE n WHEN 1 THEN 3 WHEN 3 THEN 1 ELSE n END
        FROM queue ORDER BY n|}
      [Db.number (cuts + 2)] in
    let+ _ = Database.change writing
      {|INSERT INTO track_air_credits(segment_id,artist,title)
        SELECT id,'host',CASE start_seq WHEN 1 THEN 'First' WHEN 2 THEN 'Second' ELSE 'Cut' END
        FROM segments WHERE kind='track'|} [] in
    ()));
  let station = Radio_assignment_cases.settings "Next" in
  let latest at =
    let today = ok (Database.snapshot db (fun reading ->
      let context = Radio_assignment_cases.context reading station at in
      Radio_newsroom.Desk.today reading context ~feeds:None)) in
    let title = Field.as_object (Field.need Field.as_text "title") in
    ok (Field.as_object (Field.may title "last_song") "today" today) in
  Alcotest.(check (option string)) "no full track has ended yet" None (latest 119.);
  Alcotest.(check (option string)) "at the exact end, the later start wins" (Some "Second") (latest 120.)

let with_stage state act =
  let stage = ok (Stage.open_ ~state) in
  Fun.protect ~finally:(fun () -> Stage.close stage) (fun () -> act stage)

(* The station and the stage have separate commits. Open a second connection
   as the stage producer, so the test sees only committed changes. *)
let with_vault state act =
  Db.using (Sqlite3.db_open ~mode:`NO_CREATE (Filename.concat state "broadcast.sqlite3")) act

let observe stage ~channel ~at =
  Database.snapshot (Stage.database stage) (fun _ -> Stage.observe stage ~channel ~at)

let test_stage_view ~state ~file:_ =
  let module Field = Radio_store.Fields in
  let channel = "studio" and at = 12.5 in
  let movie = String.make 64 'f' in
  with_stage state (fun stage ->
    with_vault state (fun db ->
      let insert sql args =
        Alcotest.(check int) "one record in the vault" 1 (ok (Db.change db sql args)) in
      insert
        "INSERT INTO media_assets(asset_id, kind, origin, title, creator, mime, filename, prompt, tags, created_at) \
         VALUES(?, 'video', 'generated', 'Scene', 'host', 'video/mp4', 'private.mp4', 'private prompt', '[]', 9)"
        [Db.text movie];
      let show id mode visual =
        insert
          {|INSERT INTO stage_cues(cue_id, channel_id, mode, title, actor, visual_asset, interrupt,
                                   script, speakers, chyron, started, until, created_at)
            VALUES(?, ?, ?, 'Show', 'operator', ?, 1, 'private directions',
                   '[{"name":"Rin","role":"host","speaking":true}]', '{"badge":"Live"}', 10, 60, 10)|}
          [Db.text id; Db.text channel; Db.text mode; Db.text_or_null visual];
        let view = ok (observe stage ~channel ~at) in
        let cue = ok (Field.as_object Result.ok "cue" view.cue) in
        Alcotest.(check string) "the latest cue at a tie" id (ok (Field.need Field.as_text "id" cue));
        Alcotest.(check bool) "the clock and the cue agree" view.audible
          (ok (Stage.has_audio stage ~channel ~at));
        view, cue in
      let video, cue = show (String.make 64 'a') "video" (Some movie) in
      Alcotest.(check bool) "a local video carries sound" true video.audible;
      let hidden = ["script"; "actor"; "interrupt"; "filename"; "prompt"] in
      Alcotest.(check (list string)) "no private stage or media fields" []
        (List.filter (fun name -> List.mem_assoc name cue) hidden);
      let name = Field.as_object (Field.need Field.as_text "name") in
      Alcotest.(check (list string)) "the speaker remains public" ["Rin"]
        (ok (Field.need (Field.as_list name) "speakers" cue));
      let badge = Field.as_object (Field.need Field.as_text "badge") in
      Alcotest.(check string) "the caption remains public" "Live" (ok (Field.need badge "chyron" cue));
      let inventory = `Assoc ["total", `Int 1; "counts", `Assoc ["generated_video", `Int 1]] in
      Alcotest.(check bool) "only counts leave the vault" true (Yojson.Safe.equal inventory video.media);
      let overlay, _ = show (String.make 64 'b') "talk_show" None in
      Alcotest.(check bool) "the overlay does not inherit the video's audio" false overlay.audible))

type close_after = Stop_recorded | Cues_ended | Stop_acknowledged

let test_stop_recovery close_after ~state ~file =
  let channel = "studio" and at = 12.5 and original_end = 60. in
  let cue_id = String.make 64 in
  let playing = cue_id 'a' and scheduled = cue_id 'b' in
  let other = cue_id 'c' and later = cue_id 'd' in
  let put id channel started =
    with_vault state (fun db ->
      let count = ok (Db.change db
        "INSERT INTO stage_cues(cue_id, channel_id, mode, title, actor, audio_asset, \
         speakers, chyron, started, until, created_at) \
         VALUES(?1, ?2, 'audio', 'test', 'host', ?1, '[]', '{}', ?3, ?4, ?3)"
        [ Db.text id; Db.text channel; Db.real started; Db.real original_end ]) in
      Alcotest.(check int) "one cue entered the stage" 1 count)
  in
  let check_end label id expected =
    let observed = with_vault state (fun db ->
      ok (Result.bind (Db.rows db "SELECT until FROM stage_cues WHERE cue_id = ?"
        [ Db.text id ] (fun row -> Db.real_at row 0)) Db.only)) in
    Alcotest.(check (float 0.)) label expected observed
  in
  let check_stops expected =
    check_end "the playing cue" playing expected;
    check_end "the scheduled cue" scheduled expected;
    check_end "the other channel" other original_end
  in
  let pending stage =
    Alcotest.(check bool) "a pending stop prevents a stale clock reading" true
      (Result.is_error (Stage.has_audio stage ~channel ~at));
    Alcotest.(check bool) "a pending stop prevents a stale stage view" true
      (Result.is_error (observe stage ~channel ~at))
  in
  with_stage state (fun stage ->
    put playing channel 10.;
    put scheduled channel 40.;
    put other "elsewhere" 10.;
    let db = Stage.database stage in
    let clear writer = Stage.clear stage writer ~channel ~at in
    let rolled_back = Database.transaction db (fun writer ->
      Alcotest.(check int) "both cues would stop" 2 (ok (clear writer));
      Error "the queue change failed") in
    Alcotest.(check bool) "the change rolled back" true (Result.is_error rolled_back);
    ok (Stage.settle stage);
    check_stops original_end;
    Alcotest.(check bool) "the original cue still plays" true (ok (observe stage ~channel ~at)).audible;
    Alcotest.(check int) "the stop commits with two cue identities" 2 (ok (Database.transaction db clear));
    pending stage;
    check_stops original_end;
    match close_after with
    | Stop_recorded -> ()
    | Cues_ended ->
        (* Let the real stage commit, then abort only the acknowledgement. *)
        change_file file "CREATE TRIGGER refuse_ack BEFORE DELETE ON meta \
                          BEGIN SELECT RAISE(ABORT, 'acknowledgement interrupted'); END";
        Alcotest.(check bool) "the caller learns that acknowledgement failed" true
          (Result.is_error (Stage.settle stage));
        change_file file "DROP TRIGGER refuse_ack";
        check_stops at;
        pending stage
    | Stop_acknowledged ->
        ok (Stage.settle stage);
        Alcotest.(check bool) "the acknowledged channel is silent" false
          (ok (Stage.has_audio stage ~channel ~at)));
  put later channel 13.;
  with_stage state (fun stage ->
    check_stops at;
    let view = ok (observe stage ~channel ~at) in
    Alcotest.(check bool) "the station reopens without the stopped cue" true
      (view.cue = `Null && not view.audible);
    ok (Stage.settle stage);
    check_end "a retry leaves the new cue alone" later original_end;
    Alcotest.(check bool) "the new cue plays" true (ok (Stage.has_audio stage ~channel ~at:14.)))

let test_comparison_snapshot db = Eio_mock.Backend.run_full (fun _ ->
  let module Catalog = Radio_catalog_cases in
  let module Results = Radio_search.Results in
  let module Json = Yojson.Safe.Util in
  let module Desk = Radio_desk_fixture in
  let query, other = match Catalog.pages with
    | [ left; right ] -> left, right
    | [] | [ _ ] | _ :: _ :: _ :: _ -> Alcotest.fail "expected two catalogue queries" in
  let request = Desk.accepted (Results.request (`Assoc [
    "query", `String query; "compare_with", `String other; "limit", `Int 3 ])) in
  let batch = ok (Results.collect db (Catalog.services ()) ~by:Catalog.by Catalog.station request) in
  let authorize _ ~by:_ ~at:_ = Ok Catalog.station in
  let pages = Desk.accepted (Results.publish batch ~now:(fun () -> Desk.now) ~authorize) in
  let change_one sql =
    let rows = Desk.write db (fun writer -> Database.change writer sql []) in
    Alcotest.(check int) "one recording changed" 1 rows in
  change_one {|UPDATE tracks SET tags_json='["desk"]' WHERE id='apple:1220001001'|};
  let histories = ref [] in
  let airplay ids =
    histories := List.sort String.compare (List.map Radio_station.Track.to_string ids) :: !histories;
    Ok (fun _ -> Ok `Null) in
  let read station = Radio_store.Command.read db (fun reading ->
    Results.read reading ~by:Catalog.by station pages ~airplay) in
  let reply = Desk.accepted (read Catalog.station) in
  let ids page = Json.member "tracks" page |> Json.to_list
    |> List.map (fun track -> Json.member "id" track |> Json.to_string)
    |> List.sort String.compare in
  let left = [ "apple:1220001001" ] and right = [ "apple:1220001002"; "otherShow01" ] in
  let result = `Assoc reply.fields in
  Alcotest.(check (list string)) "first page" left (ids result);
  Alcotest.(check (list string)) "second page" right (ids (Json.member "comparison" result));
  let first = Json.member "tracks" result |> Json.index 0 in
  Alcotest.(check string) "no album supplied" "" (Json.member "album" first |> Json.to_string);
  Alcotest.(check (list string)) "presenter sees current tags" [ "desk" ]
    (Json.member "tags" first |> Json.to_list |> List.map Json.to_string);
  let id = ok (Radio_station.Track.of_string (Json.member "id" first |> Json.to_string)) in
  let row = Desk.require "missing recording" (ok (Radio_store.Tracks.find db id)) in
  let public = Radio_store.Song.(fields (from_catalog row)) in
  Alcotest.(check bool) "public description omits tags" false (List.mem_assoc "tags" public);
  Desk.refused "station_changed" (read { Catalog.station with country = "JP" });
  (* The first page is still valid. Neither page can be offered alone. *)
  let invalidate sql =
    change_one sql;
    Desk.refused "recording_changed" (read Catalog.station) in
  invalidate "UPDATE tracks SET seconds=seconds+1 WHERE id='apple:1220001002'";
  invalidate "DELETE FROM tracks WHERE id='apple:1220001002'";
  Alcotest.(check (list (list string))) "only the valid pair reads history" [ left @ right ] !histories)

let test_guest_playout_order db =
  let module Panel = Radio_store.Panel in
  let module Piece = Radio_store.Piece in
  let thread = "guest-history" in
  let invite question at =
    Radio_recap_cases.voice db ~thread ~panel:false question at;
    Radio_desk_fixture.write db (fun w ->
      Panel.ask w ~question ~guest:"guest" ~prompt:"private" ~review:false ~at) in
  let exchange n =
    let question = "q" ^ string_of_int n and reply = "r" ^ string_of_int n in
    let at = float_of_int (2 * n) in
    let invitation = invite question at in
    Radio_recap_cases.answer db ~thread invitation.ask.ak_id reply (at +. 1.);
    [question; reply] in
  let first = exchange 1 in
  let later = List.concat (List.init 10 (fun i -> exchange (i + 2))) in
  let current_id = (invite "now" 30.).ask.ak_id in
  let id (line : Piece.kept) = line.piece.pc_id in
  let check label guest queue playable lines replies =
    let preview = ok (Database.snapshot db (fun reading ->
      let current = Radio_desk_fixture.require current_id (ok (Radio_store.Ask.find reading current_id)) in
      let waiting = List.map (fun key ->
        Radio_desk_fixture.require key (ok (Piece.find reading key))) queue in
      Radio_store.Transcript.for_invitation reading ~delivery:true ~preparing_for:(Some guest)
        ~waiting ~ready:(fun line -> Ok (List.mem (id line) playable)) current)) in
    Alcotest.(check (list string)) label lines (List.map id preview.lines);
    Alcotest.(check (list string)) "only answers in the preview" replies preview.private_replies in
  let queue = first @ ("now" :: later) in
  check "ten later replies play after the question" "guest" queue (first @ later)
    ["q1"; "r1"; "now"] ["r1"];
  check "ten unavailable replies do not hide an earlier recording" "guest"
    (first @ later @ ["now"]) first ["q1"; "r1"; "now"] ["r1"];
  let heard_next = first @ later in
  check "the question takes the last of ten lines" "guest" (heard_next @ ["now"]) heard_next
    ["r7"; "q8"; "r8"; "q9"; "r9"; "q10"; "r10"; "q11"; "r11"; "now"]
    ["r7"; "r8"; "r9"; "r10"; "r11"];
  check "no preview after removal from the queue" "guest" first first [] [];
  check "another guest cannot see the queued exchange" "other" queue first [] []

let test_submitted_recording db =
  let module Copy = Radio_store.Copy in
  let id, _ = Radio_card_cases.add db 9 in
  let track = ok (Radio_station.Track.of_string id) in
  let original : Copy.recording = { track; artist = "Guest"; title = "Example 9"; seconds = 120 } in
  let present label expected recording =
    Alcotest.(check bool) label expected (Option.is_some (ok (Copy.in_catalog db recording))) in
  present "the recording submitted by the author" true original;
  present "another performer" false { original with artist = "Other" };
  present "another title" false { original with title = "Other" };
  Radio_card_cases.change db "UPDATE tracks SET seconds=121 WHERE id=?" [ Db.text id ];
  present "same ID, different duration" false original;
  let revised = { original with seconds = 121 } in
  present "the revised submission" true revised;
  Radio_card_cases.change db "DELETE FROM tracks WHERE id=?" [ Db.text id ];
  present "no longer in the catalogue" false revised

let test_script_citation db =
  let module Briefs = Radio_store.Briefs in
  let module Excerpt = Radio_store.Excerpt in
  let module Shows = Radio_store.Shows in
  let module Editor = Radio_editor_cases in
  let require = Radio_desk_fixture.require in
  let station = Editor.station () in
  let channel = Radio_recipient_cases.main station in
  let start = Editor.next_start in
  let publisher : Excerpt.publisher = { channel_url = "https://example.org/channel"; credit = "Desk" } in
  let rights : Excerpt.rights = { publishers = [ "example.org", publisher ]; for_listeners = true } in
  let today = ok (Radio_store.Date.at station.zone start) in
  let fields = `Assoc [
      "video_id", `String "example0001"; "published_on", `String (Radio_store.Date.to_string today);
      "transcript_url", `String "https://example.org/transcript";
      "corroboration_url", `String "https://example.net/report";
      "before", `String "Before"; "passage", `String "Report"; "after", `String "After";
      "start_ms", `Int 1000; "end_ms", `Int 2000; "duration_ms", `Int 3000 ] in
  let excerpt =
    match Result.bind (Excerpt.request rights ~today fields)
            (Excerpt.confirmed ~channel:(Some publisher.channel_url)) with
    | Ok item -> item
    | Error _ -> Alcotest.fail "the station must accept the two-source excerpt" in
  let save words =
    Editor.save ~author:Editor.editor db station start
      (Briefs.Write { words; songs_first = None; sources = Briefs.Unchanged; excerpt = Some excerpt }) in
  let read ~host ~current =
    ok (Database.snapshot db (fun file ->
      let open Result.Syntax in
      let* place = Radio_store.Presenters.now file station channel ~at:(float_of_int start) in
      Shows.prepared file station place ~current ~host)) in
  let latest () = require "assigned host's preparation" (read ~host:"rin" ~current:true) in
  save "Opening";
  Alcotest.(check bool) "another host" true (Option.is_none (read ~host:"other" ~current:true));
  Alcotest.(check bool) "stale station settings" true (Option.is_none (read ~host:"rin" ~current:false));
  let first = latest () in
  let slot = first.occurrence.slot in
  let page = ok (Briefs.preparation slot ~rights:(Some rights) (ok (Briefs.notes db slot)))
             |> require "the editor published a preparation" in
  let id = Editor.text "id" (Yojson.Safe.Util.member "excerpt" page) in
  let cite prepared rights = ok (Shows.cited prepared ~rights:(Some rights) id) in
  let passage = require "the script points to the displayed excerpt" (cite first rights) in
  Alcotest.(check string) "credited editor" "editor" passage.prepared_by;
  Alcotest.(check string) "cited words" excerpt.passage passage.item.passage;
  Alcotest.(check bool) "rights withdrawn" true (Option.is_none (cite first Excerpt.none));
  save "Revised opening";
  let second = latest () in
  Alcotest.(check string) "latest copy" "Revised opening" second.note.words;
  Alcotest.(check bool) "the same excerpt in a new revision needs a new citation" true
    (Option.is_none (cite second rights))

let () =
  let case name test = Alcotest.test_case name `Quick (in_folder test) in
  let station name test = case name (fun ~state ~file:_ -> using state test) in
  Alcotest.run "radio store"
    [ "file", [ case "a first start" test_a_first_start; case "files of other stations" test_files_of_other_stations;
                case "a refused file" test_a_refused_file_stays_as_it_was;
                case "a failed change" test_nothing_of_a_failed_change_is_kept;
                case "a transaction that is over" test_a_transaction_that_is_over ];
      "recording window", [
        Alcotest.test_case "fractional frames on a small clock" `Quick Radio_window_cases.early_clock;
        Alcotest.test_case "the minimum and the clock limit" `Quick Radio_window_cases.limits;
        Alcotest.test_case "the last usable clock unit" `Quick Radio_window_cases.final_unit;
        Alcotest.test_case "the request and the transition fit" `Quick Radio_window_cases.song ];
      "listener count", [
        case "a report crossing an hour can retry after rollback" (fun ~state ~file ->
          using state (Radio_tally_cases.retry ~change:(change_file file));
          using state Radio_tally_cases.reopened);
        station "the sampler and operator see both waiting reports" Radio_tally_cases.concurrent ];
      "request receipts", [ case "a receipt survives a restart and a closed inbox" test_listener_receipt ];
      "script history", [
        station "pages continue within ties using only ordered ranges" Radio_history_cases.scripts ];
      "stage", [ case "the active cue and the public vault inventory" test_stage_view;
                 case "reopen after recording a stop" (test_stop_recovery Stop_recorded);
                 case "reopen after ending the cues" (test_stop_recovery Cues_ended);
                 case "reopen after acknowledgement" (test_stop_recovery Stop_acknowledged) ];
      "song notes", [
        station "the song page remains open across a clock reversal" Radio_card_cases.page_after_clock_change;
        station "a completed introduction survives clock reversal" Radio_card_cases.introduction_after_clock_change;
        station "an introduction must be complete and belong to the broadcast" Radio_card_cases.introduction_filter;
        station "song history retains the original credits and start order" Radio_card_cases.original_credits;
        case "retain two starts even after a catalogue entry disappears" (fun ~state ~file:_ ->
          using state (Radio_card_cases.recent ~directory:state));
        case "a missing reply differs from a cached null and an expired reply" (fun ~state ~file:_ ->
          using state (Radio_card_cases.replies ~directory:state));
        case "credit each source even when the work arrives after the recording" (fun ~state ~file:_ ->
          using state (Radio_card_cases.sources ~directory:state)) ];
      "note lookups", [
        case "new searches share a queue with playing and scheduled songs" (fun ~state ~file:_ ->
          using state (Radio_lookup_cases.priority ~directory:state));
        case "only expired answers and temporary failures are due again" (fun ~state ~file:_ ->
          using state (Radio_lookup_cases.timing ~directory:state));
        case "a slow failure leaves a full minute before retry" (fun ~state ~file:_ ->
          using state (Radio_lookup_cases.slow_failure ~directory:state));
        case "an answer expiring as it arrives waits before retry" (fun ~state ~file:_ ->
          using state (Radio_lookup_cases.expired_on_arrival ~directory:state)) ];
      "recording credits", [
        case "artist and work must agree independently" Radio_credit_cases.credits;
        case "publish only a complete, distinct set of album pages" Radio_credit_cases.albums;
        case "article language and excerpts count whole characters" Radio_credit_cases.article;
        case "only keep a photograph with reusable credits and an allowed address" Radio_credit_cases.photograph ];
      "note pictures", [
        case "withdraw speech during a failed replay cover lookup" (fun ~state ~file:_ ->
          using state (Radio_replay_cases.withdraw ~state ~change_file));
        case "the listener keeps the aired title with and without a notes shelf" (fun ~state ~file:_ ->
          using state (Radio_picture_cases.playlist ~directory:state));
        case "the song page uses public speech and matching credits after artwork lookup" (fun ~state ~file ->
          using state (Radio_picture_cases.current_story ~directory:state ~file ~change_file));
        case "a failed answer write rolls back its picture" (Radio_picture_cases.rollback ~change_file);
        case "match the answer and the cover URL before writing" Radio_picture_cases.associations;
        case "serve only matching bytes within the retention period" (Radio_picture_cases.page ~change_file) ];
      "panel recap", [
        station "a guest sees ready replies in playout order before the current question" test_guest_playout_order;
        station "a queued answer stays private until its own programme airs it" Radio_recap_cases.airtime;
        station "the decision time places a carried question in one slot" Radio_recap_cases.decisions;
        station "a later turn cannot reopen its thread after a stop" Radio_recap_cases.restart ];
      "presenter context", [
        station "only the presenter can read pending requests for the channel" Radio_music_context_cases.access;
        station "the latest question owns the dialogue across clock changes" Radio_music_context_cases.questions;
        station "a reviewed choice expires at the first note" Radio_music_context_cases.set_aside ];
      "aircheck", [
        station "a substitute sees only complete turns accepted for this slot" test_relief_history;
        station "a closed microphone clears recent citations" Radio_aircheck_cases.interruption;
        station "no private report without both start numbers" Radio_aircheck_cases.incomplete;
        station "a report sets the chosen songs beside the played ones" Radio_aircheck_cases.songs;
        station "zero is a boundary but corrupt numbers are storage errors" Radio_aircheck_cases.corrupt;
        case "a reflection survives reopening and an identical retry"
          (fun ~state ~file:_ -> Radio_aircheck_cases.retry (using state)) ];
      "channels", [ case "added on the air" test_added_on_the_air ];
      "editors",
      [ station "the production plan belongs to its date and editor" Radio_editor_cases.plans;
        station "only unresolved editions need attention" Radio_editor_cases.editions;
        station "research follows the next programme and its own desk" Radio_editor_cases.research;
        station "the private desk does not read tomorrow's calendar" Radio_editor_cases.desk;
        station "the next desk uses the right microphone, hour and editor" Radio_editor_cases.programme;
        station "saving the same songs again preserves their selection time" Radio_editor_cases.save_again;
        station "the next desk ignores an unreadable later booking" Radio_editor_cases.later_shift ];
      "curation",
      [ case "only the latest receipt can reissue a request after a restart" (fun ~state ~file:_ ->
          let first = using state (Radio_curation_cases.invite ~home:state) in
          using state (Radio_curation_cases.reissue ~home:state first));
        case "a private suggestion follows its recording through a handoff" (fun ~state ~file:_ ->
          using state (Radio_curation_cases.recommend ~home:state)) ];
      "invitation", [
        station "a guest who received the preview is not invited again" Radio_invitation_cases.preview_received;
        station "a pending preview moves to the cue only once" Radio_invitation_cases.preview_moved;
        station "no connected output preserves the original guest" Radio_invitation_cases.no_line;
        station "a guest declined before the question aired" Radio_invitation_cases.early_decline;
        station "a different speaker cannot be announced as the guest" Radio_invitation_cases.changed_speaker;
        station "the answer and its notice commit together" Radio_invitation_cases.guest_answer;
        station "only the guest on the verified line can continue" Radio_invitation_cases.delivery;
        station "disconnects preserve receipts and speaker changes invalidate them" Radio_invitation_cases.answer;
        station "an answer must match the revision accepted in review" Radio_invitation_cases.reviewed ];
      "panel retraction", [
        station "the host closes an unheard question and its preview" Radio_retraction_cases.pending;
        station "only a working queue transition can withdraw a guest answer" Radio_retraction_cases.guarded;
        station "only a playing answer returns a stop instruction" Radio_retraction_cases.playing;
        station "an aired answer loses the recording but keeps its airtime" Radio_retraction_cases.aired;
        case "a late failure restores both the recording and notice after reopening" (fun ~state ~file:_ ->
          let original = using state Radio_retraction_cases.fail_after_writes in
          using state (Radio_retraction_cases.retry original)) ];
      "script material", [ station "the submission still matches the recording" test_submitted_recording;
                           station "a citation belongs to one authorised revision" test_script_citation ];
      "returned scripts", [
        station "refuse a retired source but report a broken read" Radio_revision_cases.guest_reply;
        station "a guest's answer leaves for the patch at once" Radio_guest_reply_cases.prepared;
        station "only the author can revise, and the patch is asked about the new words" Radio_revision_cases.resubmit;
        station "the later of two scripts comes back first" Radio_revision_cases.returned_first;
        station "an author explains a revision without a song" Radio_revision_cases.explained;
        station "reselection replaces the recording and editorial choices" Radio_revision_cases.reselect;
        station "an unjudged pick can be dropped" Radio_revision_cases.unjudged_pick;
        station "a rewrite can bring another recording"
          Radio_revision_cases.(another_recording sent_back_for_a_rewrite);
        station "and so can a script that nobody judged" Radio_revision_cases.(another_recording without_a_verdict);
        station "an unjudged introduction must reclaim its slot on revision" Radio_revision_cases.unjudged_request;
        station "a bulletin that nobody judged can be rewritten" Radio_revision_cases.unjudged_news;
        station "revising an introduction preserves the listener's song" Radio_revision_cases.requested ];
      "presenter submissions", [
        case "a lost receipt survives reopening, but only in its own programme" (fun ~state ~file:_ ->
          let original = using state Radio_submission_cases.first in
          using state (Radio_submission_cases.reconnect original));
        station "changed attribution and private notes do not duplicate the copy" Radio_submission_cases.recredited;
        station "an introduction sent back for edits must be revised" Radio_submission_cases.returned;
        station "words that nobody judged are asked about again" Radio_submission_cases.unjudged_words;
        station "a resubmitted request must reclaim its slot" Radio_submission_cases.retry_needs_the_slot;
        station "and so is an introduction for a listener" Radio_submission_cases.unjudged_song;
        station "a listener's request allows a live introduction in a planned show"
          Radio_submission_cases.requested_in_a_planned_show ];
      "author actions", [
        station "withdrawal and the next invitation commit together" Radio_author_cases.cancel_and_advance;
        station "the next presenter was asked about already" Radio_author_cases.cancel_before_a_presenter;
        station "a bulletin does not wait for a script that a patch judges" Radio_author_cases.news_beside_a_question;
        station "the editor judges a bulletin behind an open question" Radio_author_cases.news_behind_a_question;
        station "a bulletin that a patch returned opens at once" Radio_author_cases.news_back_from_a_patch;
        station "withdrawn news uncovers the next bulletin behind a presenter" Radio_author_cases.cancel_news_before_both;
        station "a past programme cannot invite its next writer" Radio_author_cases.out_of_slot;
        station "a receipt for another channel cannot reissue this script" Radio_author_cases.unrelated_delivery;
        station "only the latest finished delivery can be replaced" Radio_author_cases.redispatch ];
      "verdicts of a patch", [
        station "an approval counts once" Radio_verdict_cases.approval;
        station "new words are asked about anew" Radio_verdict_cases.rewrite;
        station "a script that nobody judged lets the next one through" Radio_verdict_cases.unjudged;
        station "a listener's song does not wait for the presenter's pick" Radio_verdict_cases.requested;
        station "an end without a usable answer" Radio_verdict_cases.faults;
        station "a cited source is part of the question" Radio_verdict_cases.sourced;
        station "a script decided while its question was open" Radio_verdict_cases.overtaken;
        station "a script that is given up" Radio_verdict_cases.withdrawn;
        station "a question holds all that belongs to the script" Radio_question_cases.whole;
        station "a source goes along whole or not at all" Radio_question_cases.room;
        station "one source without room does not take the others with it" Radio_question_cases.several;
        station "sources whose addresses alone have no room stop the question" Radio_question_cases.crowded;
        station "earlier versions make room for the draft and its sources" Radio_question_cases.rewritten;
        station "a channel without programmes remembers yesterday" Radio_question_cases.without_programmes;
        station "a guest's answer comes with the article behind the question" Radio_question_cases.answer;
        station "an approved script is recorded and queued" Radio_release_cases.from_a_patch;
        station "an invited editor can share a name with the patch output" Radio_release_cases.from_an_invitation;
        station "a review alone cannot start a recording" Radio_release_cases.no_evidence;
        station "another request cannot release a script" Radio_release_cases.wrong_request;
        station "another revision cannot authorize this one" Radio_release_cases.wrong_revision;
        station "a request to revise cannot release a recording" Radio_release_cases.different_decision;
        station "an approval needs its settlement" Radio_release_cases.unsettled;
        station "a later verdict cannot stand in for this review" Radio_release_cases.different_review;
        station "a later handoff keeps its turn while gathering sources and awaiting the answer"
          Radio_release_cases.waiting_for_sources;
        station "a patch handoff excludes an invitation" Radio_release_cases.conflicting_reviews;
        station "only the live channel releases the next script after an invalid approval"
          Radio_release_cases.next_after_invalid;
        station "an approval lost during synthesis is withdrawn in the writer"
          Radio_release_cases.invalid_during_recording;
        case "a repair after the snapshot prevents withdrawal" (fun ~state ~file:_ ->
          using state (fun db -> using state (Radio_release_cases.repaired_before_withdrawal db)));
        station "withdrawals of successive invalid approvals roll back together"
          Radio_release_cases.withdrawal_rollback;
        station "a new approval cannot reuse the previous recording" Radio_release_cases.new_round_during_recording;
        case "a worker that starts again asks in the same words" (fun ~state ~file:_ ->
          let asked = using state Radio_verdict_cases.before_the_restart in
          using state (Radio_verdict_cases.after_the_restart asked)) ];
      "scripts", [ station "only the invited editor reads a still shared answer" Radio_review_cases.consent;
                   station "neither the invitation nor the answer can be substituted" Radio_review_cases.replacement;
                   station "a quoted exchange and a private queued answer" Radio_review_cases.broadcast;
                   station "a second invitation for the same revision" Radio_script_cases.reinvitation;
                   station "lost, refused and recalled invitations" Radio_script_cases.retry;
                   station "feedback expires when the author revises" Radio_script_cases.revision;
                   station "a guest receives feedback on the original panel line" Radio_script_cases.guest ];
      "presenter turns", [
        station "a host can respond to an aired answer without another invitation or song" Radio_speech_cases.spoken_comment;
        station "the answer changes during the recording" Radio_speech_cases.during_recording;
        station "using the same microphone turn twice rolls the question back" Radio_speech_cases.consumed_once;
        station "a requested track finishes exactly at handover"
          (fun db -> Radio_speech_cases.play_request db On_time);
        station "an intervening piece pushes the requested track past handover"
          (fun db -> Radio_speech_cases.play_request db Displaced);
        station "the running order omits the requested track"
          (fun db -> Radio_speech_cases.play_request db Missing);
        case "getting a receipt does not take another turn" (fun ~state ~file:_ ->
          let receipt = using state Radio_speech_cases.submit in
          using state (Radio_speech_cases.reconnect receipt)) ];
      "approved recordings", [
        station "a failed decision preserves the recording delay" Radio_retake_cases.deadline;
        station "the late result cannot overwrite an identical approval" Radio_retake_cases.superseded;
        station "a decision changed during the settings read" Radio_retake_cases.during_settings_read;
        case "reopening the station retains approval but not the retry delay" (fun ~state ~file:_ ->
          using state Radio_retake_cases.before_reopen;
          using state Radio_retake_cases.reopened);
        station "return the draft and accept only its new invitation" Radio_retake_cases.returned ];
      "approved queue", [
        case "a failed author notice undoes the whole pair, then a retry answers with the song"
          (fun ~state ~file:_ ->
            let request = using state Radio_release_cases.failed in
            using state (Radio_release_cases.retry request);
            using state (Radio_release_cases.reopened request));
        station "a handled withdrawal failure still rolls back" Radio_release_cases.failed_withdrawal;
        station "new curators and stricter review can each withhold a recording" Radio_release_cases.review;
        station "one extra second delays an approved selection without losing the decision"
          Radio_studio_cases.selection_deadline;
        station "a follow-up keeps its conversation" Radio_release_cases.follow_up;
        station "a guest answers in the existing conversation" Radio_release_cases.guest;
        case "a late handoff keeps the invitation for another attempt" (fun ~state ~file:_ ->
          let answer = using state Radio_studio_cases.postpone in
          using state (Radio_studio_cases.publish answer));
        case "a failed withdrawal keeps the invitation and the approved answer" (fun ~state ~file:_ ->
          let answer = using state Radio_studio_cases.refuse_withdrawal in
          using state (Radio_studio_cases.withdraw answer));
        station "a wire copy must still be published and unchanged" Radio_release_cases.wire;
        station "one private source and one receipt per spoken proposal" (Radio_citation_cases.submit ~inviting:false);
        station "a presenter can cite a fact when inviting a guest" (Radio_citation_cases.submit ~inviting:true);
        station "a returned script can get a source for the same words" (Radio_citation_cases.amend ~previous:None);
        station "a correction leaves the earlier source with its version"
          (Radio_citation_cases.amend ~previous:(Some "Eight daily"));
        station "a citation added in review stays private when inviting a guest" Radio_citation_cases.invitation;
        station "an opening names more articles than its guest gets" Radio_citation_cases.opening;
        station "a revision can take the sources away" Radio_citation_cases.removal;
        station "a private copy expires from its original date" Radio_release_cases.private_copy ];
      "approved reading", [
        station "a cancelled answer interrupts recording before installation" Radio_approved_cases.interrupted;
        station "the follow-up can start while the guest is still audible" Radio_approved_cases.question;
        station "a closing line keeps its own guest and clock" Radio_approved_cases.closing;
        station "a replacement file needs a fresh measurement" Radio_approved_cases.replaced ];
      "unread invitations", [
        station "one replacement after a delayed receipt and a late read" Radio_unread_cases.once;
        station "the host received the editor's read" Radio_unread_cases.read;
        station "a withdrawn source stays withdrawn" Radio_unread_cases.withdrawn;
        station "a refused commit leaves the same recovery available" Radio_unread_cases.failed_commit;
        case "a fresh connection has no evidence of unread mail" (fun ~state ~file:_ ->
          let first = using state Radio_unread_cases.delivered in
          using state (Radio_unread_cases.reopened first)) ];
      "newsroom", [ station "a feed change beyond the first page ends the old edition" Radio_newsroom_cases.wire_pages;
                    station "the fourth item can be picked only while both deadlines hold" Radio_newsroom_cases.wire_pick;
                    case "a calendar receipt arrives after its replacement" test_calendar_receipt;
                    station "the last full song after a page of cuts" test_latest_song;
                    station "the calendar alone decides" Radio_newsroom_cases.calendar;
                    station "the reserve desk alone decides" Radio_newsroom_cases.music;
                    station "a dismissed submission stays off the line" Radio_newsroom_cases.submission;
                    station "a plan expires when its broadcast day begins" Radio_newsroom_cases.planning;
                    station "a disabled channel retires its alert" Radio_newsroom_cases.disabled;
                    station "the end of a programme waits for no desk" Radio_newsroom_cases.programme;
                    station "a warning follows the committed deferral" Radio_newsroom_cases.publication ];
      "handover", [ case "a shortened line keeps its speaker" (test_interrupted_handover "finished");
                    case "a station song alone after midnight" (test_station_handover "track");
                    case "a station ID alone after midnight" (test_station_handover "voice");
                    case "a skipped line keeps its speaker" (test_interrupted_handover "skipped");
                    case "a failed line keeps its speaker" (test_interrupted_handover "failed");
                    case "open and close once after a late first tick" test_late_handover;
                    case "preempt before reservation" (test_preemption `Before_claim);
                    case "preempt a retry without losing an earlier receipt" (test_preemption `After_loss);
                    case "recheck the private recipient after restart" test_recipient_after_restart;
                    station "tell of a programme once when its time is over" Radio_recipient_cases.ending;
                    station "an hour outside the lineup ends nothing" Radio_recipient_cases.outside_the_lineup ];
      "breaks", [ station "a line across the closing boundary" Radio_break_cases.closing;
                  station "bulletins belong to a particular shift" Radio_break_cases.bulletins;
                  station "a failed review invitation releases the presenter" Radio_break_cases.review;
                  case "recover a fill interrupted by a bulletin" test_interrupted_fill;
                  case "one new call after a song covers a fill" test_reopened_song_gap;
                  case "a reminder follows a break across clips and restart" test_break_reminder ];
      "catalogue", [ Alcotest.test_case "exact short names and strict word rules" `Quick Radio_catalog_cases.words;
                     station "a failed video rolls back both search pages" Radio_catalog_cases.rollback;
                     station "a stale comparison stops both pages before the history lookup" test_comparison_snapshot;
                     station "a country change during search prevents registration" Radio_catalog_cases.market;
                     station "the writer rechecks the caller after a handover" Radio_catalog_cases.handover ];
      "standby", [ case "honour outstanding offers after restart" test_standby_after_restart ];
      "listener requests", [ case "reply authority and persistence" test_listener_reply ];
      "assignments", [
        station "older listener request after dismissal" Radio_assignment_cases.listener;
        station "a replacement show at the same hour" Radio_assignment_cases.booking;
        station "a committed shift wakes the sender once" Radio_assignment_cases.wired_booking;
        station "a rejected or failed shift keeps no invite" Radio_assignment_cases.booking_rollback;
        station "a substitute is needed elsewhere" (Radio_assignment_cases.substitute ~expired:false);
        station "timeout takes precedence over withdrawal" (Radio_assignment_cases.substitute ~expired:true);
        station "a guest declines before the question airs" Radio_assignment_cases.early_decline;
        station "a recorded reply is withdrawn before airing" Radio_assignment_cases.cancelled_reply;
      ] ]
