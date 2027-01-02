module Channels = Radio_store.Channels
module Command = Radio_store.Command
module Config = Radio_station.Config
module Configure = Radio_worker.Configure
module Database = Radio_store.Database
module Json = Yojson.Safe.Util

let ok = function Ok value -> value | Error why -> Alcotest.fail why

let answer = function
  | Ok page -> page
  | Error (Command.Failed why | Command.Refused { reason = why; _ }) -> Alcotest.fail why

let with_station check () =
  let folder = Filename.temp_dir "radio-configure" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree folder) (fun () ->
    let state = Filename.concat folder "state" in
    let db = ok (Database.open_ ~state) in
    Fun.protect ~finally:(fun () -> Database.close db) (fun () -> check ~folder db))

let now () = 1_800_000_000.
let fits _ = true
let unexpected_write () = Alcotest.fail "a refused reload started a write"

let no_probe _ ~seconds:_ = Alcotest.fail "unexpected file probe"

let configuration ?music_dir ?(ffprobe = no_probe) active : Configure.t =
  let services = Radio_search.Services.create ~now ~yt_dlp:None
      ~send:(fun _ -> Alcotest.fail "unexpected network request")
      ~apple:(fun () -> None) ~spotify:(fun () -> None) in
  { active = (fun () -> active); spots = (fun ~reload:_ -> Ok None); spotify_toml = None;
    services; library = { seed_file = None; music_dir; ffprobe } }

let original = {|
station = { timezone = "UTC" }
[[channels]]
id = "main"
name = "Main"
default_host = "rin"
|}

let open_night db =
  let text value = Otoml.TomlString value in
  let popup = ok (Radio_station.Lineup.pop_up (Otoml.TomlTable
      [ "id", text "night"; "name", text "Night"; "host", text "guest" ])) in
  ok (Database.transaction db (fun writer -> Channels.open_pop_up writer popup ~at:(now ())));
  ok (Channels.on_air db (ok (Config.of_toml original)))

let test_lineup_conflict ~folder:_ db =
  let active = open_night db in
  let config = configuration (Some active) in
  (* The new file is valid by itself. Only the stored pop-up has this id. *)
  let next = ok (Config.of_toml (original ^ {|
[[channels]]
id = "night"
name = "Replacement"
default_host = "newhost"
|})) in
  let load () = Ok next in
  let page = answer (Configure.status config db ~load ~now ~fits) in
  Alcotest.(check string) "the accepted lineup remains visible"
    (ok (Radio_station.Document.revision active)) (Json.member "revision" page |> Json.to_string);
  let channel row = Json.(member "id" row |> to_string, member "dynamic" row |> to_bool) in
  Alcotest.(check (list (pair string bool))) "the stored channel is still a pop-up"
    [ "main", false; "night", true ] (Json.member "channels" page |> Json.to_list |> List.map channel);
  let warning page = Json.member "config_error" page |> Json.to_string_option in
  Alcotest.(check bool) "the operator sees a configuration warning" true
    (Option.fold ~none:false ~some:(fun text -> String.trim text <> "") (warning page));
  (match Configure.status (configuration None) db ~load ~now ~fits with
   | Error (Failed _) -> ()
   | Ok _ | Error (Refused _) -> Alcotest.fail "no lineup was ever accepted");
  (match Configure.reload config db ~load ~now ~fits ~mark_effect:unexpected_write with
   | Error (Refused { code; _ }) -> Alcotest.(check string) "invalid replacement" "invalid_input" code
   | Ok _ | Error (Failed _) -> Alcotest.fail "retained settings cannot authorize reload");
  let load () = Config.of_toml original in
  let restored = answer (Configure.status config db ~load ~now ~fits) in
  Alcotest.(check (option string)) "the warning clears on a compatible read" None (warning restored)

let test_programme_conflict ~folder db =
  let module Desk = Radio_station.Desk in
  let _active = open_night db in
  let path = Filename.concat folder "station.toml" in
  let text = original ^ {|
[[channels.shows]]
start_hour = 8
end_hour = 10
title = "Morning"
|} in
  Out_channel.with_open_bin path (fun channel -> output_string channel text);
  Unix.chmod path 0o600;
  let on_air = Configure.check_edit db in
  let change host = ok (Desk.request (`Assoc [
    "action", `String "save_programmes"; "revision", `String (Desk.revision text);
    "programmes", `List [ `Assoc [
      "channel", `String "main"; "start_hour", `Int 8;
      "values", `List [ `Assoc [ "key", `String "host"; "text", `String host ] ] ] ] ])) in
  (match Desk.perform ~on_air ~fits None path (change "guest") with
   | Error (Desk.Invalid why) ->
     Alcotest.(check bool) "the operator gets the conflicting host" true
       (List.mem "guest" (String.split_on_char ' ' why))
   | Error (Desk.Private why) -> Alcotest.fail why
   | Ok _ -> Alcotest.fail "the guest is already hosting the pop-up");
  Alcotest.(check string) "the conflict changed no bytes" text (ok (Desk.read path));
  let page = ok (Result.map_error Desk.diagnostic (Desk.perform ~on_air ~fits None path (change "another"))) in
  let first field row = Json.member field row |> Json.to_list |> List.hd in
  Alcotest.(check string) "the original revision still works" "another"
    (page |> first "channels" |> first "programmes" |> Json.member "host" |> Json.to_string)

let test_unreadable_records ~folder:_ db =
  let config = configuration (Some (open_night db)) in
  let load () = Config.of_toml original in
  let changed = ok (Database.transaction db (fun writer ->
    Database.change writer "UPDATE dynamic_channels SET panelists_json = 'null'" [])) in
  Alcotest.(check int) "one stored panel is unreadable" 1 changed;
  (match Configure.check_edit db (ok (Config.of_toml original)) with
   | Error (Radio_station.Desk.Private _) -> ()
   | Ok _ | Error (Radio_station.Desk.Invalid _) -> Alcotest.fail "a storage failure cannot be shown");
  match Configure.status config db ~load ~now ~fits with
  | Error (Failed _) -> ()
  | Ok _ | Error (Refused _) -> Alcotest.fail "an unreadable channel must fail the status read"

let test_reload_folder ~folder db =
  let load () = Config.of_toml original in
  let reload ?ffprobe music_dir mark_effect =
    let config = configuration ~music_dir ?ffprobe None in
    Configure.reload config db ~load ~now ~fits ~mark_effect in
  let path = Filename.concat folder in
  Unix.symlink "missing" (path "broken");
  Out_channel.with_open_bin (path "regular") (fun _ -> ());
  Unix.symlink "regular" (path "linked-file");
  List.iter (fun name ->
    match reload (path name) unexpected_write with
    | Error (Refused { code; _ }) -> Alcotest.(check string) name "invalid_input" code
    | Ok _ | Error (Failed _) -> Alcotest.fail "unusable root should refuse reload")
    [ "regular"; "broken"; "linked-file" ];
  Unix.mkdir (path "music") 0o700;
  Unix.symlink "music" (path "linked");
  List.iter (fun name ->
    let page = answer (reload (path name) ignore) in
    Alcotest.(check int) name 0 (Json.member "local_tracks" page |> Json.to_int))
    [ "music"; "missing" ];
  (* A link to a populated folder must install its tracks. Treating every
     root link as an empty directory would otherwise also appear to work. *)
  Out_channel.with_open_bin (path "music/track.mp3") (fun _ -> ());
  let duration _ ~seconds:_ = Ok "45" in
  let page = answer (reload ~ffprobe:duration (path "linked") ignore) in
  Alcotest.(check int) "the reply includes the linked track" 1
    (Json.member "local_tracks" page |> Json.to_int);
  let status = answer (Configure.status (configuration None) db ~load ~now ~fits) in
  Alcotest.(check int) "the next status reads it from the catalogue" 1
    (Json.member "tracks" status |> Json.to_int)

module Preview = Radio_sounds.Preview
module Reel = Radio_sounds.Reel
module Date = Radio_store.Date

let calendar_station timezone =
  ok (Config.of_toml (Printf.sprintf {|
station = { timezone = "%s", timed_minutes = [15], timed_rest_seconds = 7200 }
participants = { newsroom = ["desk"], calendar_editor = "desk" }
[[channels]]
id = "main"
name = "Main"
default_host = "rin"
|} timezone))

(* Empty MPEG-1 layer III frames. Each length gives a different file
   without needing an encoder or recordings from a running station. *)
let recording masters frames kind fields =
  let header = "\xff\xfb\x90\x00" in
  let frame_bytes = 144 * 128_000 / 44_100 in
  let frame = header ^ String.make (frame_bytes - String.length header) '\000' in
  let bytes = String.concat "" (List.init frames (fun _ -> frame)) in
  let source = Filename.concat masters kind in
  Out_channel.with_open_bin source (fun channel -> output_string channel bytes);
  let digest = Fs_compat.sha256_owned_regular_file ~ownership_root:masters source
               |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string |> ok in
  let sha = match digest with Some value -> value | None -> Alcotest.fail "missing test recording" in
  Sys.rename source (Filename.concat masters (sha ^ ".mp3"));
  let seconds = ok (Radio_sounds.Mp3.seconds ~live:false bytes) in
  `Assoc (["sha256", `String sha; "seconds", `Float seconds; "kind", `String kind;
           "title", `String kind; "notice", `String "station"] @ fields)

let refused expected = function
  | Error (Command.Refused { code; _ }) -> Alcotest.(check string) "refusal" expected code
  | Error (Failed reason) -> Alcotest.fail reason
  | Ok _ -> Alcotest.fail ("accepted instead of " ^ expected)

let station_library ?music_end ~folder db station ~at ~first ~past =
  let manifest = Filename.concat folder "station-breaks.json" in
  let masters = Filename.concat folder "station-breaks" in
  let reel = Reel.create ~manifest ~folder:(Filename.concat folder "play") in
  ok (Reel.refresh reel db station);
  Alcotest.(check bool) "no calendar before publication" true
    (Option.is_none (ok (Preview.build reel station ~at)));
  Unix.mkdir masters 0o700;
  let music_dates = match music_end with
    | None -> []
    | Some last -> ["ends_at", `String last] in
  let clips = [
    recording masters 10 "bumper" [];
    recording masters 11 "original" (("music_after", `Float 0.1) :: music_dates);
    recording masters 12 "campaign" [
      "channels", `List [`String "main"]; "minute", `Int 15;
      "starts_at", `String first; "ends_at", `String past];
  ] in
  let publish () =
    Yojson.Safe.to_file manifest (`Assoc ["version", `Int 2; "clips", `List clips]);
    ok (Reel.refresh reel db station) in
  let interrupt () =
    let previous = Reel.view reel station in
    Out_channel.with_open_bin manifest (fun out -> output_string out "{");
    Alcotest.(check bool) "suspend the stale inventory before reload" true
      (Result.is_error (Reel.supply previous ~channel:"main" ~at));
    Alcotest.(check bool) "reject an incomplete publication" true (Result.is_error (Reel.refresh reel db station)) in
  reel, publish, interrupt

let publish_calendar ~folder db station ~at ~first ~past =
  let reel, publish, interrupt = station_library ~folder db station ~at ~first ~past in
  publish ();
  let build () = match ok (Preview.build reel station ~at) with
    | Some calendar -> calendar | None -> Alcotest.fail "a published calendar disappeared" in
  let status t reader = `Assoc (ok (Preview.status t station ~at ~reader ~channel:"main")) in
  build (), status, (fun () -> interrupt (); build ())

let field key row = Json.member key row |> Json.to_string
let shortages row = Json.member "timed_shortages" row |> Json.to_list

let test_supply ~folder db =
  let module Calendar = Radio_newsroom.Calendar in
  let station = calendar_station "Asia/Seoul" in
  let channel = match station.channels with
    | [channel] -> channel
    | [] | _ :: _ :: _ -> Alcotest.fail "expected a single station channel" in
  let day = Date.day (ok (Date.of_string "2026-12-31")) in
  let at = float_of_int (Radio_station.Schedule.boundary station.zone ~day ~hour:23) +. 900. in
  let past = at +. 3600. in
  let music_end = past +. 3600. in
  let reel, publish, interrupt = station_library ~music_end:"2027-01-01T01:15:00+09:00" ~folder db station ~at
      ~first:"2026-12-31T23:15:00+09:00" ~past:"2027-01-01T00:15:00+09:00" in
  let calendar = Calendar.create reel in
  let outputs = [ok (Radio_station.Text.port "desk" "desk")] in
  let report ?(current = true) time reader =
    ok (Database.snapshot db (fun file ->
      let open Result.Syntax in
      let* ctx = Radio_store.Clock.inspect file station channel ~at:time in
      Calendar.overview calendar ctx ~current ~reader ~outputs)) in
  let absent key row = Alcotest.(check bool) key false (List.mem_assoc key (Json.to_assoc row)) in
  let flag key expected row = Alcotest.(check bool) key expected (Json.member key row |> Json.to_bool) in
  let unpublished = report at Preview.Operator in
  flag "ready" false unpublished.calendar;
  flag "update_error" false unpublished.calendar;
  absent "eligible" unpublished.calendar;
  publish ();
  let playable = report at Preview.Operator in
  Alcotest.(check bool) "notice and introduced music" true playable.ready;
  Alcotest.(check string) "local month at the start" "2026-12" (field "month" playable.calendar);
  Alcotest.(check (float 0.)) "earliest expiry" past (Json.member "expires_at" playable.calendar |> Json.to_float);
  let near_end = report (past -. 0.125) Preview.Operator in
  Alcotest.(check string) "local month after midnight" "2027-01" (field "month" near_end.calendar);
  absent "campaign" (Json.member "eligible" near_end.calendar);
  Alcotest.(check (float 0.)) "only the later expiry still applies" music_end
    (Json.member "expires_at" near_end.calendar |> Json.to_float);
  let notice_only = report music_end Preview.Operator in
  flag "ready" false notice_only.calendar;
  let eligible = Json.member "eligible" notice_only.calendar in
  Alcotest.(check int) "the notice alone remains" 1 (Json.member "bumper" eligible |> Json.to_int);
  absent "original" eligible;
  Alcotest.(check bool) "unbounded material has no expiry" true (Json.member "expires_at" notice_only.calendar = `Null);
  (* The master still supplies the forecast. Reading the page cannot restore
     the play copy or treat the booked campaign as an untimed notice. *)
  let view = Reel.view reel station in
  (match ok (Reel.supply view ~channel:"night" ~at) with
   | Available { ready; eligible; expires_at } ->
     Alcotest.(check bool) "other channels retain the general material" true ready;
     absent "campaign" eligible;
     Alcotest.(check (option (float 0.))) "no expiry from a different channel" (Some music_end) expires_at
   | Unpublished | Interrupted_supply -> Alcotest.fail "expected a published library");
  let bumper = match List.find_opt (fun (clip : Reel.clip) -> clip.kind = Reel.Laws.Bumper) (Reel.clips view) with
    | Some clip -> clip
    | None -> Alcotest.fail "missing approved notice" in
  let path = Filename.concat (Filename.concat folder "play") (bumper.file :> string) in
  Sys.rename path (Filename.concat folder "offline");
  let settings () = Ok ({ station; current = true; outputs } : Calendar.settings) in
  ignore (ok (Calendar.refresh calendar db ~settings ~now:(fun () -> at)) : bool);
  let desk = report at (Preview.Member "desk") in
  Alcotest.(check bool) "the booking cannot fill a gap" false desk.ready;
  flag "ready" false desk.calendar;
  flag "editor_wired" true desk.calendar;
  Alcotest.(check string) "calendar editor" "desk" (field "editor" desk.calendar);
  let count key row = Alcotest.(check int) key 1 (Json.member key row |> Json.to_int) in
  let eligible = Json.member "eligible" desk.calendar in
  absent "bumper" eligible;
  List.iter (fun key -> count key eligible) ["original"; "campaign"];
  let december = match Json.member "months" desk.calendar |> Json.to_list with
    | first :: _ -> first
    | [] -> Alcotest.fail "missing forecast" in
  Alcotest.(check string) "first forecast month" "2026-12" (field "month" december);
  count "bumper" (Json.member "inventory" december);
  List.iter (fun (public : Calendar.overview) ->
    List.iter (fun key -> absent key public.calendar) ["editor"; "editor_wired"; "months"; "checked_at"];
    Alcotest.(check bool) "same public inventory" true (Json.member "eligible" public.calendar = eligible))
    [report at (Preview.Member "listener"); report ~current:false at Preview.Operator];
  Alcotest.(check bool) "no implicit repair" false (Sys.file_exists path);
  ok (Reel.repair reel bumper.file);
  let repaired = report at Preview.Operator in
  flag "ready" true repaired.calendar;
  absent "months" repaired.calendar;
  Alcotest.(check bool) "stale view rejected" true (Result.is_error (Reel.supply view ~channel:"main" ~at));
  interrupt ();
  let interrupted = report at Preview.Operator in
  flag "update_error" true interrupted.calendar;
  flag "ready" false interrupted.calendar;
  List.iter (fun key -> absent key interrupted.calendar) ["eligible"; "months"]

let check_two_slots ~first ~last = function
  | [gap] ->
    Alcotest.(check string) "first local occurrence" first (field "first_slot" gap);
    Alcotest.(check string) "last local occurrence" last (field "last_slot" gap);
    let count key = Json.member key gap |> Json.to_int in
    Alcotest.(check int) "actual occurrences" 2 (count "slots");
    Alcotest.(check int) "distinct eligible recordings" 1 (count "recordings");
    Alcotest.(check int) "cannot repeat inside the rest period" 1 (count "missing")
  | _ -> Alcotest.fail "expected one shortage for the campaign"

let test_calendar ~folder db =
  let station = calendar_station "Asia/Seoul" in
  let day = Date.day (ok (Date.of_string "2026-12-31")) in
  let boundary day hour = float_of_int (Radio_station.Schedule.boundary station.zone ~day ~hour) in
  let at = boundary day 23 and midnight = boundary (day + 1) 0 in
  let first_slot = "2026-12-31T23:15:00+09:00" in
  let calendar, status, interrupt = publish_calendar ~folder db station ~at
      ~first:first_slot ~past:"2027-01-01T00:16:00+09:00" in
  let months t = status t (Preview.Member "desk") |> Json.member "months" |> Json.to_list in
  let page ?(reader = Preview.Operator) ?edition ?(offset = 0) month =
    Preview.page calendar station ~at ~reader ~channel:"main" ~month ~offset ~limit:1 ~edition in
  Alcotest.(check bool) "no summary for a listener" true (status calendar (Member "listener") = `Assoc []);
  refused "newsroom_only" (page ~reader:(Member "listener") "2026-12");
  let rows = months calendar in
  Alcotest.(check (list string)) "three local months across New Year"
    ["2026-12"; "2027-01"; "2027-02"] (List.map (field "month") rows);
  let december, january = match rows with
    | dec :: jan :: _ -> dec, jan | _ -> Alcotest.fail "missing months" in
  Alcotest.(check int) "one recording for the first slot" 0 (List.length (shortages december));
  check_two_slots ~first:first_slot ~last:"2027-01-01T00:15:00+09:00" (shortages january);
  let first = answer (page "2026-12") in
  let offset = Json.member "next_offset" first |> Json.to_int in
  let edition = field "edition" first in
  refused "calendar_changed" (page ~offset "2026-12");
  refused "calendar_changed" (page ~edition "2027-01");
  let next = answer (page ~reader:(Member "desk") ~edition ~offset "2026-12") in
  let ids row = Json.member "items" row |> Json.to_list |> List.map (field "recording_id") in
  Alcotest.(check bool) "different recordings on consecutive pages" true
    (match ids first, ids next with [a], [b] -> not (String.equal a b) | _ -> false);
  Alcotest.(check bool) "local midnight invalidates the report" false
    (ok (Preview.current calendar station ~at:midnight));
  let interrupted = months (interrupt ()) in
  refused "calendar_unavailable" (page ~edition "2026-12");
  List.iter (fun row ->
    Alcotest.(check bool) "no stock while suspended" true (Json.member "inventory" row = `Assoc [])) interrupted;
  Alcotest.(check (list string)) "retain the last known campaign in missing material"
    ["2026-12-31"; "2027-01-01"; "2027-02-01"]
    (List.map (fun row -> Json.member "first_day_without_material" row |> field "campaign") interrupted)

let calendar_at_clock_change ~date ~first ~last ~past ~folder db =
  let station = calendar_station "America/New_York" in
  let day = Date.day (ok (Date.of_string date)) in
  let at = float_of_int (Radio_station.Schedule.boundary station.zone ~day ~hour:0) in
  let calendar, status, _ = publish_calendar ~folder db station ~at ~first ~past in
  let months = status calendar Preview.Operator |> Json.member "months" |> Json.to_list in
  check_two_slots ~first ~last (List.concat_map shortages months)

let chart_at updated =
  let module Services = Radio_search.Services in
  let station = { (ok (Config.of_toml original)) with country = "KR" } in
  let address = "https://rss.marketingtools.apple.com/api/v2/kr/music/most-played/100/songs.json" in
  let entry = `Assoc [ "kind", `String "songs"; "id", `String "17";
                       "artistName", `String "Guest"; "name", `String "Intro" ] in
  let feed = `Assoc [ "country", `String "kr"; "updated", `String updated; "results", `List [entry] ] in
  let send (request : Services.request) =
    Alcotest.(check string) "station storefront" address request.url;
    Alcotest.(check bool) "public GET" true (request.form = None && request.headers = []);
    Ok { Services.status = 200; body = Yojson.Safe.to_string (`Assoc [ "feed", feed ]) } in
  let no_login () = Alcotest.fail "public chart asked for a login" in
  let service = Services.create ~send ~yt_dlp:None ~now ~apple:no_login ~spotify:no_login in
  let page = ok (Services.apple_chart service station) in
  Alcotest.(check string) "source survives a refused timestamp" address (field "source_url" page);
  page

let chart_rejects updated () =
  let page = chart_at updated in
  Alcotest.(check bool) "bad time rejects the snapshot" false (Json.member "available" page |> Json.to_bool);
  Alcotest.(check bool) "no publication or ranking" true
    (Json.member "updated_at" page = `Null && Json.member "songs" page = `Null)

let chart_local_day () =
  let page = chart_at "Fri, 25 Dec 2026 00:05:00 +0900" in
  Alcotest.(check bool) "it is Thursday in UTC" true (Json.member "available" page |> Json.to_bool);
  Alcotest.(check string) "local timestamp" "2026-12-25T00:05:00+09:00" (field "updated_at" page);
  Alcotest.(check (list string)) "published entry" ["17"]
    (Json.member "songs" page |> Json.to_list |> List.map (field "apple_id"))

let test_writer_unavailable ~folder db =
  let path = Filename.concat folder "station.toml" in
  Out_channel.with_open_bin path (fun channel -> output_string channel original);
  Unix.chmod path 0o600;
  let fields = `Assoc [ "request_id", `String (String.make 64 'a'); "status", `String "dismissed" ] in
  let call = `Assoc [ "tool", `String "radio_request_reply"; "arguments", fields ] in
  let line = Yojson.Safe.to_string (`List [ `String "lane_operator"; `Bool false; call ]) in
  let ask () =
    let response = Radio_worker.exchange ~connect:(fun () -> Ok db) ~station:(Some path) ~now
        ~max_reply_bytes:524288 ~question:(fun _ _ -> Alcotest.fail "unexpected question") line in
    let page = Json.member "reply" response |> Json.member "structuredContent" in
    field "status" page, field "code" (Json.member "result" page) in
  (* An open snapshot on this very connection prevents BEGIN IMMEDIATE
     deterministically and does not require a five-second lock timeout. *)
  let busy = ok (Database.snapshot db (fun _ -> Ok (ask ()))) in
  Alcotest.(check (pair string string)) "the writer did not start"
    ("failed_before_effect", "unavailable") busy;
  Alcotest.(check (pair string string)) "the reopened writer reached the request lookup"
    ("failed_before_effect", "not_found") (ask ())

let () =
  let case name test = Alcotest.test_case name `Quick (with_station test) in
  Alcotest.run "radio configuration"
    [ "status", [ case "a new file conflicts with a live pop-up" test_lineup_conflict;
                  case "a proposed programme conflicts with a live pop-up" test_programme_conflict;
                  case "unreadable records stay an error" test_unreadable_records;
                  case "a failed writer acquisition has no effect" test_writer_unavailable ];
      "reload", [ case "a linked folder adds tracks, an unusable root refuses before writing" test_reload_folder ];
      "chart", [
        Alcotest.test_case "local Friday is still Thursday in UTC" `Quick chart_local_day;
        Alcotest.test_case "offset minutes must not carry to the next hour" `Quick
          (chart_rejects "Fri, 25 Dec 2026 09:44:55 +0960");
        Alcotest.test_case "weekday must match the local date" `Quick
          (chart_rejects "Thu, 25 Dec 2026 00:05:00 +0900");
        Alcotest.test_case "unknown offset is not UTC" `Quick
          (chart_rejects "Fri, 25 Dec 2026 09:44:55 -0000") ];
      "calendar", [
        case "a missing play copy still has a master for future months" test_supply;
        case "the newsroom reads the installed calendar across New Year" test_calendar;
        case "two occurrences of the same minute need two recordings"
          (calendar_at_clock_change ~date:"2026-11-01" ~first:"2026-11-01T01:15:00-04:00"
             ~last:"2026-11-01T01:15:00-05:00" ~past:"2026-11-01T01:16:00-05:00");
        case "a skipped hour does not consume a recording"
          (calendar_at_clock_change ~date:"2026-03-08" ~first:"2026-03-08T01:15:00-05:00"
             ~last:"2026-03-08T03:15:00-04:00" ~past:"2026-03-08T03:16:00-04:00") ] ]
