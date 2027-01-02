(* Observe the station log as a consumer of the actual JSON contract. *)
open Radio_clock_log
open Radio_clock_laws

let json obj = Yojson.Safe.to_string (`Assoc obj)
let at = [ "at", `Float 1_800_000_000.25; "channel", `String "main-2" ]

let started ?kind ?(station = `Null) air =
  let kind = match kind, station, air with
    | Some name, _, _ -> name
    | None, `Null, "song" -> "track"
    | None, `Null, ("queue" | "news" | "panel") -> "voice"
    | None, `String "reserve", _ -> "voice"
    | _ -> "spot"
  in
  `Assoc [ "air", `String air; "station", station; "id", `String "new";
           "kind", `String kind; "title", `String "오늘의 곡" ]

let set changes =
  List.map (fun (k, v) -> k, Option.value ~default:v (List.assoc_opt k changes))

let pair ?(model = `String "song") ?(extra = []) world action =
  at @ [ "world", `Assoc world; "served", `Int 0; "model", model;
         "bound", `String "slot_end"; "python", `String action ] @ extra

let read s =
  match decode s with Ok row -> row | Error why -> Alcotest.failf "refused: %s" why

let refuses s =
  match decode s with Error _ -> () | Ok _ -> Alcotest.failf "accepted: %S" s

let observe fields =
  match (read (json fields)).event with
  | Pair sample -> sample
  | Between | Fault _ -> Alcotest.fail "expected an observation"

let exact_json quiet () =
  let base = pair ~extra:[ "started", started "song" ] quiet "song" in
  let parsed = read (json base) in
  Alcotest.(check string) "channel" "main-2" parsed.channel;
  Alcotest.(check (float 0.)) "timestamp" 1_800_000_000.25 parsed.at;
  let pretty = Yojson.Safe.pretty_to_string (`Assoc base) in
  Alcotest.(check bool) "other legal whitespace" true (read pretty = parsed);
  let lexemes =
    [ {|{at:1,"channel":"main","state_error":"x"}|};
      {|{/**/"at":1,"channel":"main","state_error":"x"}|};
      {|{"at":01,"channel":"main","state_error":"x"}|};
      {|{"at":1.,"channel":"main","state_error":"x"}|};
      {|{"at":0x2,"channel":"main","state_error":"x"}|};
      {|{"at":1e400,"channel":"main","state_error":"x"}|};
      {|{"at":1e40,"channel":"main","state_error":"x"}|};
      {|{"at":true,"channel":"main","state_error":"x"}|};
      {|{"at":1,"channel":"main","state_error":"\ud800"}|};
      {|{"at":1,"channel":"main","state_error":"\udc00"}|};
      {|{"at":1,"channel":"main","state_error":"x","\u0061t":2}|};
      {|{"at":1,"channel":"main","state_error":"|} ^ "\xff" ^ {|"}|};
      {|{"at":1,"channel":"main","state_error":"|} ^ "\t" ^ {|"}|} ]
  in
  List.iter refuses lexemes;
  let escaped = read {|{"at":1,"channel":"main","state_error":"\ud83c\udfb6"}|} in
  Alcotest.(check bool) "paired surrogate" true (escaped.event = Fault "🎶");
  List.iter (fun name -> refuses (json (set [ "channel", `String name ] base)))
    [ ""; " "; "-main"; "main-"; "Upper"; "main--2"; String.make 65 'a' ];
  let above_float = 9_007_199_254_740_993 in
  let sample = observe (set [ "served", `Int above_float ] base) in
  Alcotest.(check int) "exact occurrence" above_float sample.request.served;
  List.iter (fun v -> refuses (json (set [ "served", v ] base)))
    [ `Float 1.; `Int (-1); `Bool false; `Intlit "1180591620717411303424" ]

let event_boundaries quiet () =
  let item detail = json (at @ [ "between_ticks", `Assoc detail ]) in
  let entered = [ "was", `Null; "now", `String "a"; "air", `String "news" ] in
  Alcotest.(check bool) "between" true ((read (item entered)).event = Between);
  let first = pair ~extra:[ "started", started "song" ] quiet "song" in
  List.iter (fun row -> refuses (json row))
    [ ("model", `String "song") :: first; ("state_error", `String "x") :: first;
      ("between_ticks", `Assoc entered) :: first; ("title", `String "x") :: first;
      set [ "world", `Assoc (("air", `String "song") :: quiet) ] first;
      set [ "model", `Assoc [ "refused", `String "x"; "refused", `String "x" ] ] first;
      set [ "model", `Assoc [ "unanswered", `String "other" ] ] first;
      set [ "model", `String "unknown" ] first;
      set [ "started", `Assoc [ "station", `Null; "air", `String "song"; "air", `String "song" ] ] first;
      at @ [ "between_ticks", `Assoc entered; "step", `String "x" ] ];
  List.iter (fun changes -> refuses (item (set changes entered)))
    [ [ "was", `String "a" ]; [ "now", `Null ]; [ "air", `String "nothing" ]; [ "air", `Null ] ];
  let answer model = (observe (set [ "model", model ] first)).answer in
  Alcotest.(check bool) "refused" true (answer (`Assoc [ "refused", `String "world" ]) = Refused "world");
  List.iter (fun reason ->
    let model = `Assoc [ "unanswered", `String (unavailable_name reason) ] in
    Alcotest.(check bool) "not answered" true (answer model = Unanswered reason))
    [ Starting; Late; Exited; Other_names; Not_runnable ]

let starts_and_cuts quiet () =
  let start ?kind ?station action air =
    pair ~extra:[ "started", started ?kind ?station air ] quiet action
  in
  let material row expected =
    Alcotest.(check bool) "material" true ((observe row).evidence.started = expected)
  in
  material (start "queue" "song") M_other;
  let untitled = `Assoc [ "id", `String "track-a"; "kind", `String "track"; "air", `String "song"; "station", `Null; "title", `Null ] in
  material (pair ~extra:[ "started", untitled ] quiet "queue") M_other;
  material (start ~station:(`String "signal") "read" "reading") M_other;
  material (start ~station:(`String "weather") "report" "report") M_other;
  material (start ~station:(`String "opening") "opening" "opening") M_other;
  material (start "panel" "news") M_news;
  material (start "queue" "news") M_news;
  material (start "timed" "timed") M_id;
  material (start ~kind:"spot" "queue" "queue") M_other;
  material (start ~station:(`String "reserve") "song" "song") M_other;
  material (start ~station:(`String "handover") "timed" "timed") M_id;
  material (start ~station:(`String "campaign") "timed" "timed") M_booking;
  material (start ~station:(`String "ad") "timed" "timed") M_booking;
  material (start ~station:(`String "gap") "song" "song") M_interlude;
  material (start ~station:(`String "signal") "queue" "song") M_other;
  material (start ~station:(`String "ad") "read" "reading") M_other;
  let music = set [ "air", `String "song" ] quiet in
  let cut = "cut", `String "old" in
  let gap = observe (pair ~extra:[ cut ] music "silence") in
  Alcotest.(check bool) "shortened gap" true gap.evidence.cut;
  let ahead key value =
    pair ~extra:[ "asked_ahead", `Bool true ] (set [ key, `String value ] quiet) "silence"
  in
  ignore (observe (ahead "head" "continues"));
  let held listener =
    pair ~extra:[ "turn_held", `Bool true ] (set [ "listener", `Bool listener ] quiet) "silence"
  in
  Alcotest.(check bool) "turn kept past the model's hold" true (observe (held false)).evidence.turn_held;
  List.iter (fun row -> refuses (json row))
    [ pair quiet "stop"; pair quiet "continue"; pair music "stop"; pair music "silence";
      pair ~extra:[ cut ] music "continue"; pair ~extra:[ cut ] quiet "silence";
      pair ~extra:[ "cut", `String "　" ] music "stop";
      start ~kind:"track" "timed" "timed"; start ~kind:"voice" "timed" "timed";
      start ~kind:"voice" "song" "song"; start ~kind:"track" "queue" "queue";
      start "report" "report"; start "opening" "opening"; start ~kind:"mystery" "song" "song";
      start ~station:(`String "weather") "song" "song";
      start ~station:(`String "traffic") "queue" "song";
      start ~station:(`String "opening") "timed" "timed";
      start ~station:(`String "signal") "queue" "news";
      start ~station:(`String "original") "report" "report";
      start ~station:(`String "missing") "timed" "timed";
      start "queue" "panel"; start "panel" "queue"; start "timed" "news"; start "song" "nothing";
      start "silence" "queue"; pair quiet "song"; pair ~extra:[ "started", started "queue" ] music "queue";
      pair ~extra:[ "cut", `String "new"; "started", started "queue" ] music "queue";
      held true; ahead "slot" "hostless"; ahead "head" "ready"; ahead "panel" "answer_ready" ]

module Report = Radio_clock_report

let with_file contents f =
  let file = Filename.temp_file "radio-clock" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove file) (fun () ->
    Out_channel.with_open_bin file (fun out -> output_string out contents);
    f file)

let read_report rows =
  with_file rows (fun file ->
    match Report.read file with Ok result -> result | Error msg -> Alcotest.fail msg)

let entry ?(channel = "main") ?(time = 0.) fields =
  json (set [ "channel", `String channel; "at", `Float time ] fields) ^ "\n"

let answer ?(model = `String "song") quiet =
  pair ~model ~extra:[ "started", started "song" ] quiet "song"

let same_action_different_material quiet () =
  let sample paid label =
    let state = set [ "occurrence", `Assoc [ "slot", `Int 1; "paid", `Bool paid ] ] quiet in
    let extra = [ "started", started ~station:(`String label) "timed" ] in
    entry (pair ~model:(`String "timed") ~extra state "timed")
  in
  let rows =
    sample true "ad" ^ sample true "campaign" ^ sample false "bumper"
    ^ sample true "bumper" ^ sample false "campaign"
  in
  let r = read_report rows in
  Alcotest.(check int) "three starts with the required material" 3 (Report.count r.counts Matched);
  Alcotest.(check int) "two contrary starts" 2 (Report.count r.counts Unexplained);
  let open Yojson.Safe.Util in
  let issues = Radio_clock_render.json r |> Yojson.Safe.from_string |> member "issues" |> to_list in
  let details row =
    member "line" row |> to_int,
    (member "expected_material" row |> to_string, member "observed_material" row |> to_string)
  in
  Alcotest.(check (list (pair int (pair string string)))) "a discrepancy keeps both observations"
    [ 4, ("booking", "id"); 5, ("id", "booking") ] (List.map details issues)

let coverage quiet () =
  let a = answer quiet in
  let from = 1_800_000_000. in
  let until = from +. (float_of_int Report.required_hours *. 3600.) in
  let initial = entry ~time:from a in
  let late ?channel () = entry ?channel ~time:until a in
  let missing why = answer ~model:(`Assoc [ "unanswered", `String why ]) quiet in
  let check met rows =
    let result = read_report rows in
    Alcotest.(check bool) "stage condition" met (result.failures = [])
  in
  check false "";
  check false (initial ^ entry ~time:(until -. 1.) a);
  check true (initial ^ late ());
  check false (initial ^ late ~channel:"cinema" ());
  check false (initial ^ late () ^ entry ~channel:"cinema" a);
  check true (late () ^ entry ~channel:"cinema" a ^ initial ^ late ~channel:"cinema" ());
  let good = initial ^ late () in
  List.iter (fun why ->
    check false (initial ^ entry ~time:until (missing why));
    check false (entry ~time:from (missing why) ^ late ());
    check false (good ^ entry ~channel:"cinema" (missing why));
    check true (good ^ entry (missing why)))
    [ "starting"; "exited"; "late" ];
  List.iter (fun why -> check false (good ^ entry (missing why))) [ "not_runnable"; "other_names" ];
  check false (good ^ entry (answer ~model:(`Assoc [ "refused", `String "bad state" ]) quiet));
  check false (good ^ entry (at @ [ "state_error", `String "OSError"; "step", `String "record" ]));
  check false (good ^ "{\n");
  check false (initial ^ String.trim (late ()));
  let change = at @ [ "between_ticks", `Assoc [ "was", `String "a"; "now", `Null; "air", `Null ] ] in
  check false (good ^ entry ~channel:"cinema" change);
  check true (good ^ entry change)

let replay_before_counting quiet () =
  let open Report in
  let good = entry (answer quiet) in
  let ending = float_of_int required_hours *. 3600. in
  let fake = pair ~model:(`String "queue") ~extra:[ "started", started "queue" ] quiet "queue" in
  let result = read_report (good ^ "\n" ^ entry ~time:ending fake) in
  Alcotest.(check int) "false agreement not counted" 1 (count result.counts Matched);
  Alcotest.(check int) "moved" 1 (count result.counts Drift);
  Alcotest.(check int) "observations" 2 (total result.counts);
  let expected = Disagreement ("main", ending,
      { status = Drift; recorded = Some A_queue; current = A_song; observed = A_queue; material = None }) in
  Alcotest.(check bool) "drift retains the source" true (result.issues = [ 3, expected ]);
  Alcotest.(check bool) "drift does not extend the span" true
    (List.map (fun c -> c.span) result.channels = [ Some { first = 0.; last = 0. } ]);
  let silence = entry ~time:ending (pair quiet "silence") in
  let result = read_report (good ^ silence) in
  Alcotest.(check int) "one row" 1 (count result.counts Explained);
  Alcotest.(check int) "three explanations" 3
    (List.fold_left (fun n (_, hit) -> match hit with
       | Some { hits = 1; first_line = 2 } -> n + 1
       | Some _ | None -> n) 0 result.reasons);
  Alcotest.(check bool) "adequate reproducible span" true (result.failures = []);
  let unexplained = entry ~time:ending (pair ~extra:[ "started", started "queue" ] quiet "queue") in
  let result = read_report (good ^ unexplained) in
  Alcotest.(check int) "reproducible choices" 2 (reproduced result.counts);
  Alcotest.(check bool) "unexplained fails gate" true (result.failures = [ Rejected (Unexplained, 1) ]);
  let result = read_report (good ^ silence ^ entry ~time:ending fake) in
  Alcotest.(check bool) "drift fails even with enough span" true (result.failures = [ Rejected (Drift, 1) ])

let unanswered_differences quiet () =
  let open Report in
  let ending = float_of_int required_hours *. 3600. in
  let good = entry (answer quiet) ^ entry ~time:ending (answer quiet) in
  List.iter (fun why ->
    let unheard ?(state = quiet) action extra =
      entry ~time:(ending +. 1.) (pair ~model:(`Assoc [ "unanswered", `String (unavailable_name why) ]) ~extra state action)
    in
    let result = read_report (good ^ unheard "silence" []) in
    Alcotest.(check int) "an explained difference stays unanswered" 1 (count result.counts (Unanswered why));
    Alcotest.(check bool) "and keeps the condition" true (result.failures = []);
    let result = read_report (good ^ unheard "queue" [ "started", started "queue" ]) in
    Alcotest.(check bool) "an unexplained one fails it" true
      (result.failures = [ Rejected (Unexplained_unanswered, 1) ]);
    let found = Disagreement ("main", ending +. 1.,
      { status = Unexplained_unanswered; observed = A_queue; recorded = None; current = A_song; material = None }) in
    Alcotest.(check bool) "with the replayed choice" true (result.issues = [ 3, found ]);
    Alcotest.(check int) "no answer reproduced" 2 (reproduced result.counts);
    Alcotest.(check bool) "nor extended the span" true
      (List.map (fun c -> c.span) result.channels = [ Some { first = 0.; last = ending } ]);
    let booked = set [ "occurrence", `Assoc [ "slot", `Int 1; "paid", `Bool true ] ] quiet in
    let start label = [ "started", started ~station:(`String label) "timed" ] in
    let result = read_report (good ^ unheard ~state:booked "timed" (start "ad")) in
    Alcotest.(check int) "the booked clip aired" 1 (count result.counts (Unanswered why));
    let result = read_report (good ^ unheard ~state:booked "timed" (start "bumper")) in
    Alcotest.(check bool) "an ID in place of the booked clip" true
      (List.map snd result.issues = [ Disagreement ("main", ending +. 1.,
        { status = Unexplained_unanswered; observed = A_timed; recorded = None; current = A_timed;
          material = Some { expected_material = M_booking; observed_material = M_id } }) ]))
    [ Starting; Late; Exited ]

let malformed quiet () =
  let a = answer quiet in
  let contents = entry a ^ "\n\xff\n\n" ^ entry a ^ json a in
  let result = read_report contents in
  Alcotest.(check int) "malformed last line cannot count" 2 (Report.count result.counts Report.Matched);
  Alcotest.(check int) "bad observations" 2 (Report.count result.counts Report.Unreadable);
  Alcotest.(check (list int)) "physical lines including gaps" [ 3; 6 ] (List.map fst result.issues)

let contrary_evidence quiet () =
  let paid = "occurrence", `Assoc [ "slot", `Int 5; "paid", `Bool true ] in
  let answer = "panel", `String "answer_ready" in
  let start ?station air = [ "started", started ?station air ] in
  let cases =
    [ [ "head", `String "ready" ], "queue", "silence", [];
      [ answer ], "panel", "silence", [];
      [ answer; "left", `Int 150 ], "panel", "song", start "song";
      [ paid ], "timed", "queue", start "queue";
      [ "turn", `Bool true; paid ], "timed", "panel", start "panel";
      [ "opening", `Int 30 ], "opening", "panel", start "panel";
      [ "slot", `String "reading"; "ambience", `Bool false ], "silence", "timed",
      start ~station:(`String "ad") "timed" ]
  in
  List.iter (fun (changes, recorded, action, extra) ->
    let fields = pair ~model:(`String recorded) ~extra (set changes quiet) action in
    let fields = set [ "bound", `String "timed_minute" ] fields in
    let result = read_report (entry fields) in
    Alcotest.(check int) "contradictions are not explanations" 1
      (Report.count result.counts Report.Unexplained)) cases;
  let handover = start ~station:(`String "handover") "timed" in
  let difference = pair ~extra:handover quiet "timed" in
  let stale = set [ "world", `Assoc (set [ paid ] quiet) ] difference in
  let result = read_report (entry difference ^ entry stale) in
  Alcotest.(check int) "handover fills the gap" 1 (Report.count result.counts Report.Explained);
  Alcotest.(check int) "a stale model choice cannot be excused" 1 (Report.count result.counts Report.Drift)

let report_cli quiet () =
  let run ?(json = true) path expected =
    let flags = if json then [ "--json" ] else [] in
    let args = Array.of_list ("masc-radio-decide" :: "--report" :: path :: flags) in
    let ic = Unix.open_process_args_in "../bin/masc_radio_decide.exe" args in
    let contents = In_channel.input_all ic in
    (match Unix.close_process_in ic with
     | Unix.WEXITED code -> Alcotest.(check int) "exit code" expected code
     | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> Alcotest.fail "report program interrupted");
    contents
  in
  let open Yojson.Safe.Util in
  let ending = float_of_int Report.required_hours *. 3600. in
  let good = entry (answer quiet) ^ entry ~time:ending (pair quiet "silence") in
  let fail = entry (pair ~model:(`String "queue") ~extra:[ "started", started "queue" ] quiet "queue") in
  let path = with_file good (fun path ->
    let summary = Yojson.Safe.from_string (run path 0) in
    Alcotest.(check bool) "met" true (summary |> member "met" |> to_bool);
    Alcotest.(check int) "unique explained" 1 (summary |> member "counts" |> member "explained" |> to_int);
    Alcotest.(check int) "all applicable reasons" 3
      (summary |> member "rules" |> to_list
       |> List.fold_left (fun n rule -> n + (rule |> member "hits" |> to_int)) 0);
    let channel = summary |> member "channels" |> index 0 in
    Alcotest.(check (float 0.)) "span" ending (channel |> member "span" |> member "last" |> to_float);
    ignore (run ~json:false path 0);
    path)
  in
  ignore (run path 2);
  List.iter (fun reason ->
    let no_answer = answer ~model:(`Assoc [ "unanswered", `String reason ]) quiet in
    with_file (good ^ "\n" ^ entry ~time:11. no_answer) (fun path ->
      let summary = Yojson.Safe.from_string (run path 1) in
      let issue = summary |> member "issues" |> index 0 in
      Alcotest.(check int) "missing executable source line" 4 (issue |> member "line" |> to_int);
      Alcotest.(check string) "recorded reason" reason (issue |> member "status" |> to_string);
      Alcotest.(check string) "affected channel" "main" (issue |> member "channel" |> to_string);
      Alcotest.(check (float 0.)) "failure at" 11. (issue |> member "at" |> to_float)))
    [ "not_runnable"; "other_names" ];
  let unheard = pair ~model:(`Assoc [ "unanswered", `String "late" ]) ~extra:[ "started", started "queue" ] quiet "queue" in
  with_file (good ^ entry unheard) (fun path ->
    let summary = Yojson.Safe.from_string (run path 1) in
    let issue = summary |> member "issues" |> index 0 in
    Alcotest.(check string) "unanswered difference" "unexplained_unanswered" (issue |> member "status" |> to_string);
    Alcotest.(check bool) "nothing recorded" true (member "recorded" issue = `Null);
    Alcotest.(check string) "replayed choice" "song" (issue |> member "current" |> to_string);
    ignore (run ~json:false path 1));
  with_file (good ^ "\n" ^ fail) (fun path ->
    let summary = Yojson.Safe.from_string (run path 1) in
    let issue = summary |> member "issues" |> index 0 in
    Alcotest.(check int) "physical line" 4 (issue |> member "line" |> to_int);
    Alcotest.(check string) "status" "drift" (issue |> member "status" |> to_string);
    Alcotest.(check string) "new assessment" "song" (issue |> member "current" |> to_string);
    Alcotest.(check string) "stored choice" "queue" (issue |> member "recorded" |> to_string);
    Alcotest.(check bool) "not met" false (summary |> member "met" |> to_bool))

(* Past stations wrote a free notice, a song, two countdowns on opposite
   sides of the same song length, and a late response. Keep the historical
   format readable without depending on a running encoder. *)
let station_packets quiet () =
  let base = set [ "occurrence", `Assoc [ "slot", `Int 5; "paid", `Bool false ];
                   "ambience", `Bool false ] quiet in
  let line served bound row =
    entry ~time:1_800_000_000. (set [ "served", `Int served; "bound", `String bound ] row) in
  let notice = started ~station:(`String "handover") "timed" in
  let timed = line 4 "slot_end" (pair ~model:(`String "timed") ~extra:[ "started", notice ] base "timed") in
  let song ?model world = line 5 "timed_minute" (answer ?model world) in
  let near left = song ~model:(`String "report") (set [ "left", `Int left; "report", `Int 30 ] base) in
  let late = song ~model:(`Assoc [ "unanswered", `String "late" ]) base in
  let raw = String.concat "" [ timed; song base; near 199; near 200; late ] in
  let result = read_report raw in
  let open Report in
  let check key expected =
    Alcotest.(check int) "station packets" expected (count result.counts key)
  in
  check Unreadable 0;
  check Drift 0;
  check Matched 2;
  check Explained 1;
  check Unexplained 1;
  check (Unanswered Late) 1;
  Alcotest.(check (list int)) "equal length is not an overrun" [ 4 ] (List.map fst result.issues);
  Alcotest.(check bool) "only the first song exceeded the minute" true
    (List.assoc Free_timed_minute result.reasons = Some { hits = 1; first_line = 3 })

let cases quiet =
  [ Alcotest.test_case "replay a legacy station countdown" `Quick (station_packets quiet);
    Alcotest.test_case "contrary evidence keeps its discrepancy" `Quick (contrary_evidence quiet);
    Alcotest.test_case "the report command verifies every answer" `Quick (report_cli quiet);
    Alcotest.test_case "the start must satisfy the booking" `Quick (same_action_different_material quiet);
    Alcotest.test_case "only answer spans count per channel" `Quick (coverage quiet);
    Alcotest.test_case "replay before counting a recorded choice" `Quick (replay_before_counting quiet);
    Alcotest.test_case "differences without an answer" `Quick (unanswered_differences quiet);
    Alcotest.test_case "physical lines and incomplete appends" `Quick (malformed quiet);
    Alcotest.test_case "strict JSON, names and whole seconds" `Quick (exact_json quiet);
    Alcotest.test_case "disjoint events and unavailable answers" `Quick (event_boundaries quiet);
    Alcotest.test_case "material, actual choice and transport" `Quick (starts_and_cuts quiet) ]
