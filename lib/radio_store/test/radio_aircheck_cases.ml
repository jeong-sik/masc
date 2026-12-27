module Aircheck = Radio_store.Aircheck
module Config = Radio_station.Config
module Db = Addon_database
module Shifts = Radio_store.Shifts
module Field = Radio_store.Fields
module Rota = Radio_store.Rota

open Radio_desk_fixture

let change = Radio_break_cases.change
let id n = Printf.sprintf "%064x" n
let host = "rin"
let owner = Some host
let editor = Some "editor"
let schedule presenter = ok (Config.of_toml (Printf.sprintf {|
station = { timezone = "UTC" }
participants = { newsroom = ["editor"] }
[[channels]]
id = "main"
name = "Main"
shows = [ { start_hour = 0, end_hour = 1, title = "Morning", host = %S } ]
|} presenter))
let station = schedule host

let line db programme n =
  change db
    "INSERT INTO segments(id,kind,status,speaker,text,audio_file,duration,programme_key, \
                          created_at,started_at,ends_at,start_seq) \
     VALUES (?1,'voice','finished',?2,'A question','voice',1,?3,100,100+?4,101+?4,?4)"
    [ Db.text (id n); Db.text host; Db.text programme; Db.number n ]

let field read name view = ok (Field.as_object (Field.need read name) "aircheck" view)

let check_lines expected view =
  let turn = Field.as_object (Field.need Field.as_text "voice_segment_id") in
  let actual = field (Field.as_list turn) "lines" view in
  Alcotest.(check (list string)) "only completed turns within this assignment" (List.map id expected) actual

let interruption db =
  let ctx = Radio_assignment_cases.context db station 120. in
  let programme = require "missing programme" ctx.programme in
  let can_cite n =
    Option.is_some (ok (Aircheck.citation db ctx ~current:true ~host ~segment:(id n))) in
  let recent () = ok (Aircheck.recent db ctx ~current:true ~host ~reader:owner) in
  line db programme 2;
  Alcotest.(check bool) "the presenter can cite this turn" true (can_cite 2);
  write db (fun writer -> Shifts.close_channel writer "main" ~now:103.);
  line db programme 4;
  Alcotest.(check bool) "the closed microphone cannot be cited" false (can_cite 2);
  check_lines [4] (require "missing turn after reopening" (recent ()));
  (* The clock moves back before either start. Only the playout order
     records which turn was last when the microphone closed again. *)
  let tail = Yojson.Safe.to_string (`List [ `String (id 4); `String (id 2) ]) in
  write db (fun writer -> Database.set_meta writer "playout_tail:main" tail);
  Alcotest.(check bool) "the last turn is still live" true (can_cite 4);
  write db (fun writer -> Shifts.close_channel writer "main" ~now:101.);
  let closed_by_time =
    ok (Database.rows db "SELECT segment_id FROM channel_closures WHERE channel = ?"
          [ Db.text "main" ] (fun row -> Db.text_at row 0)) in
  Alcotest.(check (list string)) "only the first closure matched a start by time"
    [ id 2 ] closed_by_time;
  Alcotest.(check (option string)) "the second closure recorded the last start in playout order"
    (Some "4") (ok (Database.meta db "host_lines_through:main"));
  Alcotest.(check bool) "a corrected clock cannot revive a citation" false (can_cite 4);
  Alcotest.(check bool) "no earlier turn is offered" true (Option.is_none (recent ()));
  line db programme 5;
  check_lines [5] (require "missing turn after the clock correction" (recent ()));
  Alcotest.(check bool) "the next turn can be cited" true (can_cite 5)

let ended = 200.
let panels = 32
let cut_turn = 4
let final_start = cut_turn + panels
let shift = id 0
let on_air db =
  Radio_break_cases.on_air db;
  (* The worker requires a 64-digit shift identifier. *)
  change db "UPDATE shifts SET id=? WHERE id='active'" [ Db.text shift ]

let prepare db =
  on_air db;
  let speak = line db "show" in
  speak 1;
  write db (fun writer -> Shifts.observe writer shift ~programme:"show" ~now:102.);
  speak 2;
  speak 3;
  (* A cut line followed by a full page of panel speech. *)
  speak cut_turn;
  change db "UPDATE segments SET duration=2 WHERE id=?" [ Db.text (id cut_turn) ];
  let count = write db (fun writer -> Database.change writer
    "WITH RECURSIVE panel(n) AS (VALUES (1) UNION ALL SELECT n+1 FROM panel WHERE n<?) \
     INSERT INTO segments(id,kind,status,speaker,text,audio_file,duration,programme_key, \
                          created_at,started_at,ends_at,start_seq,is_panel) \
     SELECT 'guest-'||n,'voice','finished','rin','Panel','voice',1,'show',100, \
            100+?2+n,101+?2+n,?2+n,1 FROM panel"
    [ Db.number panels; Db.number cut_turn ]) in
  Alcotest.(check int) "one page of ineligible turns" panels count;
  Alcotest.(check int) "one shift ended" 1
    (write db (fun writer -> Shifts.complete writer ~channel:"main" ~now:ended));
  (* A later start has a wall time inside the shift after a clock correction. *)
  speak (final_start + 1)

let read db actor =
  Command.read db (fun db ->
    Aircheck.report db station ~current:true ~actor ~channel:None ~id:shift ~at:ended)

let report db actor =
  let _, fields = accepted (read db actor) in
  List.assoc_opt "my_aircheck" fields

let review n revision change =
  [ "reflection_revision", `Int revision;
    "self_review", `Assoc [ "voice_segment_id", `String (id n);
                            "observation", `String "A pause"; "change", `String change ] ]

let reflect db ~effects ~actor ~fits n revision change =
  let correction = ok (Aircheck.correction (review n revision change)) in
  Command.in_one_piece db ~now:(fun () -> ended) (fun writer ~now ->
    Aircheck.reflect writer station ~current:true ~actor ~channel:None ~id:shift ~at:now
      ~fits:(fun _ -> fits) ~mark_effect:(fun () -> incr effects) correction)

let boundaries db first last =
  change db "UPDATE shift_airtime SET after_start_seq=?, through_start_seq=? WHERE shift_id=?"
    [ first; last; Db.text shift ]

let incomplete db =
  prepare db;
  let effects = ref 0 in
  List.iter (fun (first, last) ->
    boundaries db (Db.number_or_null first) (Db.number_or_null last);
    Alcotest.(check bool) "no attribution by time" true (Option.is_none (report db owner));
    refused "stale_self_review" (reflect db ~effects ~actor:owner ~fits:true 3 0 "Listen"))
    [ Some 1, None; None, Some final_start; None, None ];
  Alcotest.(check int) "no writes" 0 !effects;
  boundaries db (Db.number 1) (Db.number final_start);
  let view = require "private report after restoring the interval" (report db owner) in
  Alcotest.(check int) "no hidden revision" 0 (field Field.as_whole "reflection_revision" view)

let corrupt db =
  on_air db;
  write db (fun writer -> Shifts.observe writer shift ~programme:"show" ~now:101.);
  line db "show" 1;
  Alcotest.(check int) "finish the first turn" 1
    (write db (fun writer -> Shifts.complete writer ~channel:"main" ~now:ended));
  let view () = require "first turn starts after zero" (report db owner) in
  check_lines [1] (view ());
  let effects = ref 0 in
  let failed = function
    | Error (Command.Failed _) -> ()
    | Error (Command.Refused { code; _ }) -> Alcotest.failf "storage error became refusal %s" code
    | Ok _ -> Alcotest.fail "corrupt interval was accepted" in
  List.iter (fun (first, last) ->
    boundaries db first last;
    failed (read db owner);
    failed (reflect db ~effects ~actor:owner ~fits:true 1 0 "Listen");
    Alcotest.(check bool) "the editor still gets only the shared report" true
      (Option.is_none (report db editor)))
    [ Db.number (-1), Db.number 1; Db.number 2, Db.number 1;
      Db.number 0, Db.number (-1); Db.number 0, Db.real 0.5 ];
  boundaries db (Db.number 0) (Db.number 1);
  Alcotest.(check int) "no attempted write" 0 !effects;
  Alcotest.(check int) "no revision after recovery" 0 (field Field.as_whole "reflection_revision" (view ()))

let later_programmes db report =
  (* Start 1 covers the first half-second. Starts 2 through 36 fill
     [102,137). Start 37 was recorded only after the shift ended. *)
  change db "UPDATE segments SET started_at=99.5, ends_at=100.5 WHERE id=?" [ Db.text (id 1) ];
  let gap () =
    let clock = require "missing report clock" (List.assoc_opt "clock" (report ())) in
    field Field.as_real "unlogged_seconds" clock in
  let before = gap () in
  Alcotest.(check (float 0.)) "sound across the start counts toward coverage" 64.5 before;
  let later = id 90 in
  change db
    "INSERT INTO shifts(id,channel,slot_start,slot_end,host,status,created_at,updated_at) \
     VALUES (?,'main',90,150,'rin','on_air',90,90)" [ Db.text later ];
  let observe programme now =
    write db (fun writer -> Shifts.observe writer later ~programme ~now) in
  observe "before-the-slot" 99.75;
  let at_start = gap () in
  observe "during-the-slot" 103.5;
  let starts = ok (Database.rows db
    "SELECT after_start_seq FROM shift_airtime WHERE shift_id=? ORDER BY seq" [ Db.text later ]
    (fun row -> Db.number_at row 0)) in
  Alcotest.(check (list int)) "both observations follow the completed shift"
    [ final_start + 1; final_start + 1 ] starts;
  Alcotest.(check (pair (float 0.) (float 0.))) "a later clock correction cannot cut either sound"
    (before, before) (at_start, gap ())

let retry reopen =
  let effects = ref 0 in
  let invoke db ~by ~roster ~fits action fields =
    let request = accepted (Rota.request (`Assoc
      (("action", `String action) :: ("shift_id", `String shift) :: fields))) in
    Rota.invoke db ~load:(fun () -> Ok roster) ~by ~now:(fun () -> ended)
      ~mic:(fun _ -> Alcotest.fail "a closed shift does not send invitations")
      ~returns:(fun _ -> None) ~fits ~mark_effect:(fun () -> incr effects) request in
  let request db by = invoke db ~by ~roster:station ~fits:(fun _ -> true) in
  let send db revision change =
    request db owner "reflect" (review 3 revision change) in
  let page db by =
    let reply = accepted (request db by "report" []) in
    ok (Field.as_object Result.ok "shift report" reply) in
  let view db = require "missing private report" (List.assoc_opt "my_aircheck" (page db owner)) in
  reopen (fun db ->
    prepare db;
    check_lines [3; 2] (view db);
    let clock = require "missing report clock" (List.assoc_opt "clock" (page db owner)) in
    Alcotest.(check int) "the first and post-shift starts are outside the recorded interval"
      (final_start - 1) (field Field.as_whole "starts" clock);
    let removed = invoke db ~by:owner ~roster:(schedule "sangsu") ~fits:(fun _ -> true) in
    refused "unauthorized_participant" (removed "report" []);
    refused "unauthorized_participant" (removed "reflect" (review 3 0 "Listen"));
    refused "forbidden" (request db editor "reflect" (review 3 0 "Listen"));
    refused "stale_self_review" (request db owner "reflect" (review cut_turn 0 "Listen"));
    let too_small = invoke db ~by:owner ~roster:station ~fits:(fun _ -> false) in
    refused "response_too_large" (too_small "report" []);
    refused "response_too_large" (too_small "reflect" (review 3 0 "Listen"));
    Alcotest.(check int) "no effects before a fitting reply" 0 !effects;
    Alcotest.(check int) "no saved note after refusal" 0 (field Field.as_whole "reflection_revision" (view db));
    ignore (accepted (send db 0 "Listen")));
  reopen (fun db ->
    let retry = accepted (send db 0 "Listen") in
    Alcotest.(check int) "same note after reopening" 1 (field Field.as_whole "reflection_revision" retry);
    refused "stale_reflection" (send db 0 "Pause");
    ignore (accepted (send db 1 "Pause"));
    Alcotest.(check int) "two distinct changes" 2 !effects);
  reopen (fun db ->
    let private_view = view db in
    Alcotest.(check int) "revision after the edit" 2 (field Field.as_whole "reflection_revision" private_view);
    let correction = Field.as_object (Field.need Field.as_text "change") in
    Alcotest.(check string) "saved correction" "Pause"
      (field correction "reflection" private_view);
    let shared = List.remove_assoc "my_aircheck" (page db owner) in
    List.iter (fun reader ->
      Alcotest.(check bool) "other readers get only the shared report" true
        (Yojson.Safe.equal (`Assoc shared) (`Assoc (page db reader)))) [ None; editor ];
    later_programmes db (fun () -> page db owner))
