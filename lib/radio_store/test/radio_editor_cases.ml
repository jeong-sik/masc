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
  Alcotest.(check string) "newsroom tool" "radio_newsroom" (text "tool" call);
  Alcotest.(check string) "assigned channel" "main" (text "channel" call);
  Alcotest.(check string) "action" action (text "action" call);
  Alcotest.(check int) "the offered time" start (number "slot_start" call)

let plans db =
  let config = station () in
  let start = tomorrow config in
  let before = changes db in
  let page = accepted (plan ~start db config editor) in
  Alcotest.(check int) "next broadcast day" start (number "slot_start" page);
  List.iter2 (fun row at -> suggested row "brief" at) (shows page) [ start; start + next_start ];
  refused "no_programme" (plan ~start:(start + next_start) db config editor);
  refused "no_programme" (plan ~start:(number "slot_end" page) db config editor);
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

let save_again db =
  let module Songs = Radio_store.Show_songs in
  let config = station () in
  let id, _ = Radio_card_cases.add db 1 in
  let track = ok (Radio_station.Track.of_string id) in
  let revision () =
    let page = accepted (Command.read db (fun file ->
      Shows.open_to_edit file config ~channel:"main" ~start:next_start ~outputs ~actor:editor ~now)) in
    page.revision in
  let choose at reason available =
    let choice = `Assoc [ "track_id", `String id; "reason", `String reason ] in
    let request = accepted (Songs.request (`Assoc
      [ "action", `String "choose_songs"; "channel", `String "main"; "slot_start", `Int next_start;
        "brief_revision", `String (revision ()); "songs", `List [choice] ])) in
    let changed = ref false in
    let ready _ _ ~channel:_ ~now:_ = Ok available in
    let page = accepted (Songs.invoke db ~load:(fun () -> Ok config) ~outputs ~ready ~actor:editor
      ~now:(fun () -> at) ~fits:(fun _ -> true) ~mark_effect:(fun () -> changed := true) request) in
    let row = only (Json.to_list (Json.member "song_list" page)) in
    let saved = only (ok (Database.rows db "SELECT chosen_at FROM show_songs" []
      (fun row -> Addon_database.real_at row 0))) in
    !changed, saved, Json.to_bool (Json.member "plays_without_a_presenter" row) in
  let check = Alcotest.(check (triple bool (float 0.) bool)) in
  check "first save" (true, now, false) (choose now "Opening" []);
  check "availability changes without a second write" (false, now, true)
    (choose (now +. 8.) "Opening" [track]);
  check "a different reason starts a new comparison" (true, now +. 9., true)
    (choose (now +. 9.) "Reprise" [track])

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
  let remaining = List.filter (fun row -> Json.member "suggested_call" row <> `Null) (rows ()) in
  suggested (only remaining) "brief" second;
  save db config first Briefs.Take_back;
  save db config second (draft Briefs.Unchanged);
  let done_rows = rows () in
  Alcotest.(check (list string)) "each show keeps its own decision" [ "withdrawn"; "prepared" ]
    (List.map (text "status") done_rows);
  List.iter (fun row ->
    Alcotest.(check bool) "no pending edition key" true (Json.member "edition" row = `Null);
    Alcotest.(check bool) "no further brief requested" true (Json.member "suggested_call" row = `Null))
    done_rows;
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
  let live = ok (Database.snapshot db (fun file ->
    let open Result.Syntax in
    let* ctx = Radio_store.Clock.inspect file config (Radio_recipient_cases.main config) ~at:now in
    Radio_store.Programme_page.live file ctx ~current:true ~actor:editor ~rights:None)) in
  Alcotest.(check string) "the live page does not load that calendar" "Morning" (text "title" live.show);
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

(* The panel guest sol is free now but will be on a different microphone
   when Later starts. Both shows start together. Only main has an editor. *)
let programme db =
  let module Page = Radio_store.Programme_page in
  let config = ok (Config.of_toml {|
station = { timezone = "UTC" }
participants = { hosts = ["rin", "sol"], panelists = ["yun", "sol", "min"], newsroom = ["editor", "other"] }
[[channels]]
id = "main"
name = "Main"
shows = [
  { start_hour = 0, end_hour = 1, title = "Morning", host = "rin", panelists = ["sol"] },
  { start_hour = 2, end_hour = 3, title = "Later", host = "rin", panelists = ["sol", "yun"], music_editor = "editor" }
]
[[channels]]
id = "second"
name = "Second"
shows = [ { start_hour = 2, end_hour = 3, title = "Elsewhere", host = "sol" } ]
|}) in
  let main = Radio_recipient_cases.main config in
  let second = List.find_opt (fun (ch : Config.channel) -> ch.id = "second") config.channels
    |> require "second channel" in
  request db config Editors.Music_research;
  deliver db (next db);
  save ~author:editor db config next_start (in_progress ());
  let before = changes db in
  let view channel at read = ok (Database.snapshot db (fun file ->
    let open Result.Syntax in
    let* ctx = Radio_store.Clock.inspect file config channel ~at in
    read file ctx)) in
  let live ?(current = true) at actor =
    view main at (Page.live ~current ~actor ~rights:None) in
  let upcoming channel actor =
    view channel now (Page.next ~current:true ~actor ~rights:None ~outputs ~heartbeat:None) in
  let hidden key row = Alcotest.(check bool) key false (List.mem_assoc key (Json.to_assoc row)) in
  let has_copy row =
    let note = Json.member "preparation" row in
    Alcotest.(check string) "the assigned team's copy" "Opening note" (text "body" note);
    Alcotest.(check string) "the actual editor" "editor" (text "author" note) in
  let job = "my_music_assignment" in
  let host = Some "rin" and invited = Some "yun" and busy = Some "sol" in
  Alcotest.(check (list string)) "free before the other show" [ "sol" ] (live now host).available;
  let next_show, work = upcoming main editor in
  let assigned = Json.member job next_show in
  suggested assigned "brief" next_start;
  Alcotest.(check string) "still working" "working" (text "state" assigned);
  Alcotest.(check bool) "the actual private task" true (work.research = [ assigned ]);
  let side, side_work = upcoming second editor in
  Alcotest.(check int) "simultaneous start" next_start (number "start" side);
  Alcotest.(check bool) "the editor still has the main task" true (side_work.research = work.research);
  hidden job side;
  hidden "preparation" side;
  Alcotest.(check (list string)) "free at the upcoming start" [ "yun" ]
    (Json.member "panelists" next_show |> Json.to_list |> List.map Json.to_string);
  let start = float_of_int next_start in
  List.iter (fun actor ->
    let upcoming, _ = upcoming main actor in
    let current = live start actor in
    hidden job upcoming;
    hidden job current.show;
    has_copy upcoming;
    has_copy current.show) [ host; invited; other; None ];
  List.iter (fun actor ->
    let upcoming, _ = upcoming main actor in
    hidden job upcoming;
    hidden "preparation" upcoming;
    hidden "preparation" (live start actor).show) [ busy; Some "min" ];
  hidden "preparation" (live (start -. 1.) host).show;
  hidden "preparation" (live ~current:false start host).show;
  Alcotest.(check (list int)) "the page leaves assignments untouched" before (changes db)
