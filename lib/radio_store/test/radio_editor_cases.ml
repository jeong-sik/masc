module Briefs = Radio_store.Briefs
module Config = Radio_station.Config
module Editors = Radio_store.Editors
module Json = Yojson.Safe.Util
module Research = Radio_store.Research
module Schedule = Radio_station.Schedule
module Shifts = Radio_store.Shifts
module Shows = Radio_store.Shows

open Radio_desk_fixture

let station ?(editor = "editor") ?(staffed = true) () =
  let later = if staffed then Printf.sprintf ", music_editor = %S" editor else "" in
  ok (Config.of_toml (Printf.sprintf {|
station = { timezone = "UTC" }
participants = { newsroom = ["editor", "other"] }
[[channels]]
id = "main"
name = "Main"
brief_editor = %S
shows = [
  { start_hour = 0, end_hour = 1, title = "Morning", host = "rin", music_editor = %S },
  { start_hour = 2, end_hour = 3, title = "Later", host = "rin"%s }
]
|} editor editor later))

let outputs = List.map (fun who -> ok (Radio_station.Text.port "desk" who)) [ "editor"; "other" ]
let hour = 60 * 60
let next_start = 2 * hour
let tomorrow (config : Config.t) =
  snd (Schedule.broadcast_day config.zone (Radio_store.Instant.second now))

let plan ?(current = true) ?heartbeat ?start db config actor =
  Command.read db (fun file ->
    Editors.day_plan file config ~channel:"main" ~actor ~current ~at:now ~heartbeat ~start)

let work ?(current = true) ?(wired = outputs) ?heartbeat db config actor =
  ok (Database.snapshot db (fun file ->
    Editors.mine file config ~actor ~outputs:wired ~current ~at:now ~heartbeat))

let request db config job =
  write db (fun writer -> Editors.request writer config job ~outputs ~current:true ~at:now ~heartbeat:None)

let changes db =
  ok (Database.rows db "SELECT total_changes()" [] (fun row -> Addon_database.number_at row 0))

let only = function [ item ] -> item | rows -> Alcotest.failf "expected one item, got %d" (List.length rows)
let number key row = Json.member key row |> Json.to_int
let text key row = Json.member key row |> Json.to_string
let shows page = Json.member "shows" page |> Json.to_list
let editor = Some "editor"
let other = Some "other"

let suggested row action start =
  let call = Json.member "suggested_call" row in
  Alcotest.(check string) "assigned channel" "main" (text "channel" call);
  Alcotest.(check string) "action" action (text "action" call);
  Alcotest.(check int) "the offered time" start (number "slot_start" call)

let plans db =
  let config = station () in
  let start = tomorrow config in
  let before = changes db in
  let page = accepted (plan ~start db config editor) in
  Alcotest.(check int) "next broadcast day" start (number "slot_start" page);
  let editions page = List.map (text "edition") (shows page) in
  let keys = editions page in
  Alcotest.(check int) "two distinct editions" 2 (List.length (List.sort_uniq String.compare keys));
  Alcotest.(check (list string)) "operator reads the same plan" keys (editions (accepted (plan db config None)));
  refused "unauthorized_host" (plan db config other);
  refused "no_programme" (plan ~current:false db config editor);
  refused "no_programme" (plan ~start:(start + 1) db config editor);
  let heartbeat = float_of_int start in
  refused "no_programme" (plan ~heartbeat db config editor);
  let empty (w : Editors.work) =
    Alcotest.(check bool) "no private reminder" true (List.is_empty w.plans) in
  empty (work ~heartbeat db config editor);
  empty (work ~wired:[] db config editor);
  empty (work ~current:false db config editor);
  empty (work db config other);
  empty (work db config None);
  let reassigned = station ~editor:"other" () in
  empty (work db reassigned editor);
  refused "unauthorized_host" (plan db reassigned editor);
  let fresh = editions (accepted (plan db reassigned other)) in
  Alcotest.(check bool) "the former editor owns neither edition" false (List.exists (fun key -> List.mem key keys) fresh);
  suggested (only (work db reassigned other).plans) "day_plan" start;
  Alcotest.(check (list int)) "readers left the database untouched" before (changes db)

let save ?(author = None) db config start edit =
  write db (fun writer ->
    let file = Database.reading writer in
    let page = accepted (Shows.open_to_edit file config ~channel:"main" ~start ~outputs ~actor:author ~now) in
    match Briefs.save writer config.zone page.show.slot ~asked:page.asked ~author ~revision:page.revision edit ~at:now with
    | Ok _ -> Ok ()
    | Error (Briefs.Not_done detail) -> Error detail
    | Error (Changed_meanwhile | Of_another_month | Guests_wait_for_no_song | Not_saved _) ->
      Error "the operator could not edit this programme")

let draft sources = Briefs.Write { words = "Opening note"; songs_first = None; sources; excerpt = None }

let in_progress () =
  let page = `Assoc [ "artist", `String "Sample"; "title", `String "Catalogue entry";
                      "publisher", `String "Archive"; "url", `String "https://example.org/item";
                      "fact", `String "First edition"; "reason", `String "Check the source" ] in
  let sources = require "missing source" (ok (Research.sources (`Assoc [ "discovery", page ]))) in
  let check = ok (Research.check (`Assoc [ "state", `String "working"; "note", `String "Check date" ])) in
  draft (Briefs.New { sources; check = Some check; years_ago = None })

let editions db =
  let config = station () in
  request db config Editors.Day_plans;
  deliver db (next db);
  request db config Editors.Day_plans;
  Alcotest.(check bool) "delivery stopped the repeated alert" true (List.is_empty (due db));
  let missing () = number "missing" (only (work db config editor).plans) in
  Alcotest.(check int) "delivery alone finished neither show" 2 (missing ());
  let rows () = shows (accepted (plan db config editor)) in
  let first, second = match rows () with
    | [ a; b ] -> number "slot_start" a, number "slot_start" b
    | _ -> Alcotest.fail "both programmes belong to tomorrow" in
  save db config first (draft Briefs.Unchanged);
  Alcotest.(check int) "one unprepared edition" 1 (missing ());
  save db config first Briefs.Take_back;
  save db config second (draft Briefs.Unchanged);
  let done_rows = rows () in
  Alcotest.(check (list string)) "each show keeps its own decision" [ "withdrawn"; "prepared" ]
    (List.map (text "status") done_rows);
  List.iter (fun row -> Alcotest.(check bool) "no pending edition key" true (Json.member "edition" row = `Null)) done_rows;
  Alcotest.(check bool) "the plan needs no further work" true (List.is_empty (work db config editor).plans)

let research db =
  let config = station () in
  let no_assignment (w : Editors.work) =
    Alcotest.(check bool) "no private research" true (List.is_empty w.research) in
  no_assignment (work db config editor);
  let gap = station ~staffed:false () in
  request db gap Editors.Music_research;
  no_assignment (work db gap editor);
  Alcotest.(check bool) "an unstaffed show cannot be skipped" true (List.is_empty (due db));
  request db config Editors.Music_research;
  let notice = next db in
  let before = changes db in
  let row = only (work db config editor).research in
  let start = next_start in
  suggested row "brief" start;
  Alcotest.(check string) "research was assigned" "assigned" (text "state" row);
  no_assignment (work db config other);
  no_assignment (work db config None);
  no_assignment (work ~wired:[] db config editor);
  no_assignment (work db gap editor);
  let changed = station ~editor:"other" () in
  no_assignment (work db changed editor);
  no_assignment (work db changed other);
  Alcotest.(check (list int)) "no acknowledgement or reassignment" before (changes db);
  deliver db notice;
  suggested (only (work db config editor).research) "brief" start;
  save ~author:editor db config start (in_progress ());
  let pending = only (work db config editor).research in
  Alcotest.(check string) "partial work keeps the assignment" "working" (text "state" pending);
  suggested pending "brief" start;
  no_assignment (work db config other);
  save db config start (draft Briefs.Called_off);
  no_assignment (work db config editor)

let desk db =
  let config = station () in
  request db config Editors.Music_research;
  let expected = only (work db config editor).research in
  (* A broken date in the temporary station makes any visit to the
     production calendar fail. A research-only read still has a desk. *)
  write db (fun writer -> Database.set_meta writer "production_day_start" "damaged");
  let full = Database.snapshot db (fun file ->
    Editors.mine file config ~actor:editor ~outputs ~current:true ~at:now ~heartbeat:None) in
  Alcotest.(check bool) "the general report reads the production calendar" true (Result.is_error full);
  let assignments actor = ok (Database.snapshot db (fun file ->
    Editors.assignments file config ~actor ~outputs ~current:true ~at:now)) in
  let before = changes db in
  let item = only (assignments editor) in
  let slot = number "slot_start" (Json.member "suggested_call" expected) in
  suggested item "brief" slot;
  Alcotest.(check string) "same research status" (text "state" expected) (text "state" item);
  Alcotest.(check bool) "another editor has no assignment" true (List.is_empty (assignments other));
  Alcotest.(check (list int)) "the short report made no writes" before (changes db)

let later_shift db =
  let config = station () in
  let channel = Radio_recipient_cases.main config in
  let first = tomorrow config in
  let status = require "no committed shift" (Shifts.status_of_string "committed") in
  let shift = ok (Shifts.shift ~channel:channel.id ~start:first ~until:(first + hour)
    ~title:"Morning" ~host:"rin" ~status ~roster:false ~note:"") in
  ignore (write db (fun writer -> Shifts.book writer shift ~continues:false ~at:now));
  request db config Editors.Music_research;
  let notice = next db in
  (* Break only tomorrow's persisted booking. Reading the entire lineup
     must fail, but today's next desk and its queued notice remain usable. *)
  let changed = write db (fun writer -> Database.change writer
    "UPDATE shifts SET status='damaged' WHERE channel=? AND slot_start=?"
    [ Addon_database.text channel.id; Addon_database.number first ]) in
  Alcotest.(check int) "only the later booking" 1 changed;
  let all = Shows.desks db config channel ~outputs ~now in
  Alcotest.(check bool) "a full schedule encounters the damaged booking" true (Result.is_error all);
  let short = ok (Database.snapshot db (fun file ->
    Editors.assignments file config ~actor:editor ~outputs ~current:true ~at:now)) in
  suggested (only short) "brief" next_start;
  let ctx = Radio_assignment_cases.context db config now in
  Radio_assignment_cases.decision "the next programme can still ask" Radio_store.Recipients.Deliver
    (Editors.check db ctx notice ~outputs ~current:true ~heartbeat:None)
