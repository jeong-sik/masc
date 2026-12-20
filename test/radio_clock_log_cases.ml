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
  material (start ~station:(`String "campaign") "timed" "timed") M_other;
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
      ahead "slot" "hostless"; ahead "head" "ready"; ahead "panel" "answer_ready" ]

let cases quiet =
  [ Alcotest.test_case "strict JSON, names and whole seconds" `Quick (exact_json quiet);
    Alcotest.test_case "disjoint events and unavailable answers" `Quick (event_boundaries quiet);
    Alcotest.test_case "material, actual choice and transport" `Quick (starts_and_cuts quiet) ]
