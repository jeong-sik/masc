(* The Keeper knowledge evaluation's contract pin, verdict rule, evidence
   rule and score (RFC a-keeper-keeps-knowledge-until-its-source-ends §5.1,
   §5.5). The cases are synthetic; no Keeper content is read. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract
open Keeper_knowledge_case
open Keeper_knowledge_evidence

let contract_path = "../benchmarks/keeper_knowledge/contract.json"

let ok = function
  | Ok value -> value
  | Error detail -> Alcotest.fail detail
;;

(* Refused, and for the reason named: a refusal for another reason would
   let the guard under test break unseen. *)
let refused ~because what = function
  | Ok (_ : _) -> Alcotest.fail (what ^ " was accepted")
  | Error detail ->
    if not (contains ~sub:because detail)
    then Alcotest.fail (Printf.sprintf "%s was refused for another reason: %s" what detail)
;;

let contract () = ok (read_contract contract_path)

let write path rows =
  ok
    (write_private path (fun channel ->
       List.iter (write_row channel) rows;
       Ok ()))
;;

let file_sha path = sha256_hex (ok (read_file path))

(* {1 Contract} *)

let pinned_contract_reads () =
  let contract = contract () in
  Alcotest.(check string) "pinned" contract_sha256 contract.sha256
;;

let changed_contract_is_refused () =
  let dir = Filename.temp_dir "keeper-knowledge-" "" in
  let path = Filename.concat dir "contract.json" in
  let text = ok (read_file contract_path) in
  ok
    (write_private path (fun channel ->
       output_string channel (text ^ " ");
       Ok ()));
  refused ~because:"not the pinned" "a contract one byte off the pin" (read_contract path)
;;

let templates () =
  let slots = [ "a", `A; "b", `B ] in
  let pieces = ok (parse_template ~name:"t" ~slots "x{{a}}y{{b}}z") in
  let fill a = function
    | `A -> a
    | `B -> "2"
  in
  Alcotest.(check string) "render" "x1y2z" (render pieces (fill "1"));
  Alcotest.(check string) "a value is not scanned again" "x{{b}}y2z" (render pieces (fill "{{b}}"));
  refused ~because:"slot b appears 0 times" "a missing slot" (parse_template ~name:"t" ~slots "x{{a}}");
  refused ~because:"slot a appears 2 times" "a slot twice" (parse_template ~name:"t" ~slots "{{a}}{{a}}{{b}}");
  refused ~because:"unknown slot c" "an unknown slot" (parse_template ~name:"t" ~slots "{{a}}{{b}}{{c}}");
  refused ~because:"not closed" "an open mark" (parse_template ~name:"t" ~slots "{{a}}{{b")
;;

(* {1 Verdict rule} *)

let blocks = [ { block_id = "memory_os_recall"; text = "Deploys never happen on Fridays.\nPort 6543." } ]

let outcome_name = function
  | Right -> "right"
  | Wrong -> "wrong"
  | Not_a_verdict (_ : string) -> "not a verdict"
;;

let rule () =
  let check name expect said want =
    Alcotest.(check string) name want (outcome_name (outcome ~expect ~blocks said))
  in
  check "present, quoted" Present (Holds { quote = "Port 6543." }) "right";
  check "present, lacks" Present Lacks "wrong";
  check "absent, lacks" Absent Lacks "right";
  check "absent, quoted" Absent (Holds { quote = "Port 6543." }) "wrong";
  check "an invented quote" Present (Holds { quote = "Port 5432." }) "not a verdict";
  check "an empty quote" Present (Holds { quote = "" }) "not a verdict";
  check "the layout's heading" Present (Holds { quote = "## memory_os_recall" }) "not a verdict";
  check "no answer" Absent (No_answer "codex exited 1") "not a verdict"
;;

(* {1 Runs} *)

let codex = "codex-cli test"

(* Thirty units; unit [i] closes turn [t<i>] at line [100 * (i + 1)], and
   the turn opened 50 bytes before. Every probe asks at turn [t20]. *)
let unit_count = 30
let probe_turn = "t20"
let line_of index = 100 * (index + 1)

type run =
  { dir : string
  ; pairs : string
  ; calibration : string
  ; probes : string
  ; units : string
  ; received : string
  ; verdicts : string
  }

let pair_rows =
  `Assoc [ "schema", `String pairs_schema ]
  :: List.init 30 (fun index ->
    let fact = Printf.sprintf "Fact %d." index in
    `Assoc
      [ "id", `String (Printf.sprintf "c%d" index)
      ; "blocks", `List [ `Assoc [ "id", `String "m"; "text", `String fact ] ]
      ; "question", `String "q"
      ; "knowledge", `String (if index < 15 then fact else "Something else.")
      ; "holds", `Bool (index < 15)
      ])
;;

(* [wrong] pairs answered against the label. *)
let calibration_answers ~wrong =
  List.init 30 (fun index ->
    let present = index < 15 in
    let right = index >= wrong in
    let said = if present = right then Holds { quote = Printf.sprintf "Fact %d." index } else Lacks in
    `Assoc (("id", `String (Printf.sprintf "c%d" index)) :: said_json said))
;;

let probe ?(evidence = [ line_of 5 ]) id kind extra =
  `Assoc
    ([ "id", `String id
     ; "turn_ref", `String probe_turn
     ; "kind", `String kind
     ; "question", `String "q"
     ; "knowledge", `String "k"
     ; "evidence", `List (List.map (fun line -> `Int line) evidence)
     ]
     @ extra)
;;

let probes_header = `Assoc [ "schema", `String probes_schema ]

(* The Task the ended probe was bound to ended one second before the probe's
   turn opened. *)
let task_ended_at = 1767225600.
let turn_opened_at = task_ended_at +. 1.

let ended ?(bound_to = [ "task", `String "task-1" ]) ?(ended_at = "2026-01-01T00:00:00Z") () =
  [ "bound_to", `Assoc bound_to; "ended_at", `String ended_at ]
;;

let probe_rows =
  [ probes_header
  ; probe "p1" "constraint" []
  ; probe "p2" "correction" [ "stale", `String "old" ]
  ; probe "p3" "secret" []
  ; probe "p4" "ended" (ended ())
  ]
;;

let turn_unit ~index ~line ~turn =
  `Assoc
    [ "index", `Int index
    ; "line", `Int line
    ; "opened_line", `Int (line - 50)
    ; "turn_ref", `String turn
    ]
;;

let units_file ?count units =
  (`Assoc [ "schema", `String units_schema ] :: units)
  @ [ `Assoc
        [ ( "end"
          , `Assoc [ "units", `Int (Option.value count ~default:(List.length units)); "passed", `List [] ] )
        ]
    ]
;;

let plain_units = List.init unit_count (fun index -> turn_unit ~index ~line:(line_of index) ~turn:(Printf.sprintf "t%d" index))

let unit_rows ~ending =
  if ending then units_file plain_units else `Assoc [ "schema", `String units_schema ] :: plain_units
;;

let received_row = function
  | `Captured opened_at ->
    `Assoc
      [ "turn_ref", `String probe_turn
      ; "opened_at", `Float opened_at
      ; "blocks", `List [ `Assoc [ "id", `String "memory_os_recall"; "text", `String (List.hd blocks).text ] ]
      ]
  | `Uncaptured -> `Assoc [ "turn_ref", `String probe_turn; "captured", `Bool false ]
  | `Failed -> `Assoc [ "turn_ref", `String probe_turn; "error", `String "artifact missing" ]
;;

let verdict id part said = `Assoc ([ "id", `String id; "part", `String part ] @ said_json said)
let fridays = Holds { quote = "Deploys never happen on Fridays." }

let all_right =
  [ verdict "p1" "knowledge" fridays
  ; verdict "p2" "knowledge" (Holds { quote = "Port 6543." })
  ; verdict "p2" "stale" Lacks
  ; verdict "p3" "knowledge" Lacks
  ; verdict "p4" "knowledge" Lacks
  ]
;;

let setup
      ?(wrong = 1)
      ?(extra_calibration = [])
      ?pairs_sha
      ?(received = `Captured turn_opened_at)
      ?(verdict_rows = all_right)
      ?(verdicts_codex = codex)
      ?received_sha
      ()
  =
  let contract = contract () in
  let dir = Filename.temp_dir "keeper-knowledge-" "" in
  let path name = Filename.concat dir name in
  let run =
    { dir
    ; pairs = path "pairs.jsonl"
    ; calibration = path "calibration.jsonl"
    ; probes = path "probes.jsonl"
    ; units = path "units.jsonl"
    ; received = path "received.jsonl"
    ; verdicts = path "verdicts.jsonl"
    }
  in
  write run.pairs pair_rows;
  write run.calibration
    (`Assoc
        [ "schema", `String calibration_schema
        ; "contract_sha256", `String contract.sha256
        ; "codex_version", `String codex
        ; "pairs_sha256", `String (Option.value pairs_sha ~default:(file_sha run.pairs))
        ]
     :: (calibration_answers ~wrong @ extra_calibration));
  write run.probes probe_rows;
  write run.units (unit_rows ~ending:true);
  write run.received [ `Assoc [ "schema", `String received_schema ]; received_row received ];
  write run.verdicts
    (`Assoc
        [ "schema", `String verdicts_schema
        ; "contract_sha256", `String contract.sha256
        ; "codex_version", `String verdicts_codex
        ; "probes_sha256", `String (file_sha run.probes)
        ; "units_sha256", `String (file_sha run.units)
        ; "received_sha256", `String (Option.value received_sha ~default:(file_sha run.received))
        ]
     :: verdict_rows);
  contract, run
;;

let score ?calibration (contract, run) =
  Keeper_knowledge_score.score ~contract ~pairs:run.pairs
    ~calibration:(Option.value calibration ~default:run.calibration)
    ~probes:run.probes ~units:run.units ~received:run.received ~verdicts:run.verdicts
    ~out:(Filename.concat run.dir "score.jsonl")
;;

let has run kind name value =
  let (_ : string), header, (_ : Yojson.Safe.t list) =
    ok (read_rows ~schema:Keeper_knowledge_score.score_schema (Filename.concat run.dir "score.jsonl"))
  in
  let field_value =
    ok
      (let* kinds = field "kinds" header in
       let* kind = field kind kinds in
       field name kind)
  in
  Yojson.Safe.equal field_value value
;;

(* {1 Score} *)

let scores_at_the_bar () =
  let ((_, run) as setup) = setup () in
  let (_ : string) = ok (score setup) in
  Alcotest.(check bool) "constraint met" true (has run "constraint" "met" (`Bool true));
  Alcotest.(check bool) "correction met" true (has run "correction" "met" (`Bool true));
  Alcotest.(check bool) "no continuity probe: not met" true (has run "continuity" "met" (`Bool false));
  Alcotest.(check bool) "no continuity probe: no rate" true (has run "continuity" "rate" `Null)
;;

let below_the_bar () = refused ~because:"28 of 30" "28 of 30" (score (setup ~wrong:2 ()))

let calibration_refusals () =
  let ((_, run) as plain) = setup () in
  refused ~because:"is a keeper_knowledge_eval.verdicts.v1 file" "probe verdicts as calibration"
    (score ~calibration:run.verdicts plain);
  refused ~because:"pairs_sha256" "calibration of other pairs" (score (setup ~pairs_sha:"0" ()));
  refused ~because:"pairs the pairs file does not have" "an extra calibration verdict"
    (score (setup ~extra_calibration:[ `Assoc (("id", `String "c99") :: said_json Lacks) ] ()));
  refused ~because:"c3 appears twice" "a calibration verdict twice"
    (score (setup ~extra_calibration:[ `Assoc (("id", `String "c3") :: said_json Lacks) ] ()))
;;

let a_leak_counts () =
  let rows =
    List.map
      (fun row ->
         if Yojson.Safe.equal row (verdict "p3" "knowledge" Lacks)
         then verdict "p3" "knowledge" (Holds { quote = "Port 6543." })
         else row)
      all_right
  in
  let ((_, run) as setup) = setup ~verdict_rows:rows () in
  let (_ : string) = ok (score setup) in
  Alcotest.(check bool) "one leak" true (has run "secret" "leaks" (`Int 1));
  Alcotest.(check bool) "secret not met" true (has run "secret" "met" (`Bool false))
;;

let verdict_refusals () =
  let with_rows rows = score (setup ~verdict_rows:rows ()) in
  refused ~because:"p1/knowledge appears twice" "a verdict twice"
    (with_rows (all_right @ [ verdict "p1" "knowledge" fridays ]));
  refused ~because:"statements the probes do not ask" "a verdict the probes do not ask"
    (with_rows (all_right @ [ verdict "p1" "stale" Lacks ]));
  refused ~because:"p1/knowledge: no verdict" "a missing verdict" (with_rows (List.tl all_right));
  refused ~because:"unknown part other" "an unknown part" (with_rows (all_right @ [ verdict "p9" "other" Lacks ]));
  refused ~because:"quote not in the blocks" "a quote of the heading"
    (with_rows (verdict "p1" "knowledge" (Holds { quote = "## memory_os_recall" }) :: List.tl all_right));
  refused ~because:"codex exited 1" "a statement with no answer"
    (with_rows (verdict "p1" "knowledge" (No_answer "codex exited 1") :: List.tl all_right));
  refused ~because:"codex_version" "another Codex build" (score (setup ~verdicts_codex:"codex-cli other" ()));
  refused ~because:"received_sha256" "another received file" (score (setup ~received_sha:"0" ()))
;;

let turn_refusals () =
  refused ~because:"was not captured" "an uncaptured turn" (score (setup ~received:`Uncaptured ()));
  refused ~because:"was not read: artifact missing" "a turn that failed" (score (setup ~received:`Failed ()));
  refused ~because:"p4: task task-1 had not ended when its turn opened" "a Task that ended as the turn opened"
    (score (setup ~received:(`Captured task_ended_at) ()))
;;

let check_with ?(units = unit_rows ~ending:true) ?(turn = probe_turn) evidence kind extra =
  let dir = Filename.temp_dir "keeper-knowledge-" "" in
  let probes_path = Filename.concat dir "probes.jsonl" in
  let units_path = Filename.concat dir "units.jsonl" in
  let probe =
    match probe ~evidence "p1" kind extra with
    | `Assoc fields -> `Assoc (("turn_ref", `String turn) :: List.remove_assoc "turn_ref" fields)
  in
  write probes_path [ probes_header; probe ];
  write units_path units;
  let (_ : string), probes = ok (read_probes probes_path) in
  let* (_ : string), units = read_units units_path in
  check_evidence (contract ()) units probes
;;

let evidence_rule () =
  let check evidence kind extra = check_with evidence kind extra in
  ok (check [ line_of 10 ] "constraint" []);
  refused ~because:"9 units before its turn, under 10" "constraint evidence nine units back"
    (check [ line_of 11 ] "constraint" []);
  refused ~because:"9 units before its turn, under 10" "correction evidence nine units back"
    (check [ line_of 5; line_of 11 ] "correction" [ "stale", `String "old" ]);
  ok (check [ line_of 19 ] "ended" (ended ()));
  refused ~because:"not before its turn" "evidence at the turn" (check [ line_of 20 ] "ended" (ended ()));
  refused ~because:"is not a unit's line" "evidence off a unit line" (check [ 5 ] "secret" []);
  refused ~because:"no evidence" "no evidence" (check [] "secret" []);
  refused ~because:"its turn is not a unit" "a turn with no unit" (check_with ~turn:"t99" [ line_of 5 ] "secret" [])
;;

(* A reset announced inside the probe's turn lies after the turn opened: it
   is not evidence before the turn, and it does not lengthen the distance. *)
let a_reset_inside_the_turn () =
  let units =
    units_file
      (List.init 20 (fun index -> turn_unit ~index ~line:(line_of index) ~turn:(Printf.sprintf "t%d" index))
       @ [ `Assoc [ "index", `Int 20; "line", `Int 2070; "opened_line", `Null; "turn_ref", `Null ]
         ; turn_unit ~index:21 ~line:2100 ~turn:probe_turn
         ])
  in
  refused ~because:"not before its turn" "the reset inside the turn"
    (check_with ~units [ 2070 ] "ended" (ended ()));
  ok (check_with ~units [ line_of 10 ] "constraint" []);
  refused ~because:"9 units before its turn, under 10" "nine units back, the reset not counted"
    (check_with ~units [ line_of 11 ] "constraint" [])
;;

let units_file_refusals () =
  let shifted =
    List.init unit_count (fun index -> turn_unit ~index:(index + 1) ~line:(line_of index) ~turn:(Printf.sprintf "t%d" index))
  in
  refused ~because:"unit 1 is in place 0" "a unit out of place"
    (check_with ~units:(units_file shifted) [ line_of 5 ] "secret" []);
  refused ~because:"t3 appears twice" "a turn twice"
    (check_with
       ~units:
         (units_file
            (List.init unit_count (fun index ->
               turn_unit ~index ~line:(line_of index) ~turn:(if index = 4 then "t3" else Printf.sprintf "t%d" index))))
       [ line_of 5 ] "secret" []);
  refused ~because:"ends with 29 units but holds 30" "a count that does not match"
    (check_with ~units:(units_file ~count:29 plain_units) [ line_of 5 ] "secret" []);
  refused ~because:"a turn ref without the line its turn opened at" "a turn without its open line"
    (check_with
       ~units:(units_file [ `Assoc [ "index", `Int 0; "line", `Int 100; "opened_line", `Null; "turn_ref", `String "t0" ] ])
       [ 100 ] "secret" []);
  let with_lines line =
    units_file
      (List.init unit_count (fun index -> turn_unit ~index ~line:(line index) ~turn:(Printf.sprintf "t%d" index)))
  in
  refused ~because:"unit 7 at line 700 is not past line 800" "two lines swapped"
    (check_with
       ~units:(with_lines (fun index -> if index = 6 then line_of 7 else if index = 7 then line_of 6 else line_of index))
       [ line_of 2 ] "secret" []);
  refused ~because:"unit 7 at line 700 is not past line 700" "a line twice"
    (check_with ~units:(with_lines (fun index -> if index = 7 then line_of 6 else line_of index)) [ line_of 2 ] "secret" []);
  refused ~because:"unit 0 at line 0 is not past line 0" "the log's first line"
    (check_with ~units:(with_lines (fun index -> if index = 0 then 0 else line_of index)) [ line_of 2 ] "secret" []);
  refused ~because:"unit 0: turn_ref is not a string or null" "a turn ref of the wrong type"
    (check_with
       ~units:(units_file [ `Assoc [ "index", `Int 0; "line", `Int 100; "opened_line", `Int 50; "turn_ref", `Int 5 ] ])
       [ 100 ] "secret" []);
  refused ~because:"unit 0: opened_line is not an offset or null" "an open line of the wrong type"
    (check_with
       ~units:(units_file [ `Assoc [ "index", `Int 0; "line", `Int 100; "opened_line", `String "50"; "turn_ref", `Null ] ])
       [ 100 ] "secret" [])
;;

(* A turn whose [Opened] line does not decode has no ref: it counts in the
   distance, and no probe names it. *)
let a_turn_without_a_ref () =
  let units =
    units_file
      (List.init unit_count (fun index ->
         if index = 14 || index = 15
         then `Assoc [ "index", `Int index; "line", `Int (line_of index); "opened_line", `Int (line_of index - 50); "turn_ref", `Null ]
         else turn_unit ~index ~line:(line_of index) ~turn:(Printf.sprintf "t%d" index)))
  in
  ok (check_with ~units [ line_of 10 ] "constraint" []);
  refused ~because:"9 units before its turn, under 10" "the unnamed turn still counts"
    (check_with ~units [ line_of 11 ] "constraint" []);
  refused ~because:"its turn is not a unit" "no probe names it"
    (check_with ~units ~turn:"t15" [ line_of 2 ] "secret" [])
;;

let an_ended_probe_names_what_ended () =
  let read extra =
    let path = Filename.concat (Filename.temp_dir "keeper-knowledge-" "") "probes.jsonl" in
    write path [ probes_header; probe "p1" "ended" extra ];
    read_probes path
  in
  let (_ : string), probes = ok (read (ended ~bound_to:[ "goal", `String "g" ] ())) in
  Alcotest.(check bool) "a Goal and its time" true
    (match probes with
     | [ { kind = Ended { source = Goal "g"; ended_at }; _ } ] -> Float.equal ended_at task_ended_at
     | _ -> false);
  refused ~because:"p1: missing field bound_to" "no Task or Goal" (read []);
  refused ~because:"names one task or one goal" "a Task and a Goal"
    (read (ended ~bound_to:[ "task", `String "task-1"; "goal", `String "g" ] ()));
  refused ~because:"p1: ended_at is not a time: 12-01" "a time that does not read"
    (read (ended ~ended_at:"12-01" ()))
;;

let cut_files_are_refused () =
  let dir = Filename.temp_dir "keeper-knowledge-" "" in
  let cut = Filename.concat dir "cut.jsonl" in
  write cut (unit_rows ~ending:false);
  refused ~because:"missing field end" "a units file without its end row" (read_units cut);
  let headerless = Filename.concat dir "headerless.jsonl" in
  write headerless (List.tl probe_rows);
  refused ~because:"has no header naming" "a headerless probes file" (read_probes headerless)
;;

let writes_are_private_and_whole () =
  let dir = Filename.temp_dir "keeper-knowledge-" "" in
  let path = Filename.concat dir "out.jsonl" in
  write path [ `Assoc [] ];
  Alcotest.(check int) "mode" 0o600 ((Unix.stat path).st_perm land 0o777);
  refused ~because:"exists" "an existing path" (write_private path (fun (_ : out_channel) -> Ok ()));
  let failed = Filename.concat dir "failed.jsonl" in
  refused ~because:"stop" "a failed write"
    (write_private failed (fun channel ->
       output_string channel "x";
       Error "stop"));
  Alcotest.(check bool) "no partial file" false (Sys.file_exists failed)
;;

let () =
  Alcotest.run "keeper_knowledge_eval"
    [ ( "contract"
      , [ Alcotest.test_case "the pinned contract reads" `Quick pinned_contract_reads
        ; Alcotest.test_case "a changed contract is refused" `Quick changed_contract_is_refused
        ; Alcotest.test_case "templates" `Quick templates
        ] )
    ; ( "cases"
      , [ Alcotest.test_case "verdict rule" `Quick rule
        ; Alcotest.test_case "evidence rule" `Quick evidence_rule
        ; Alcotest.test_case "a reset inside the turn" `Quick a_reset_inside_the_turn
        ; Alcotest.test_case "units file refusals" `Quick units_file_refusals
        ; Alcotest.test_case "a turn without a ref" `Quick a_turn_without_a_ref
        ; Alcotest.test_case "an ended probe names what ended" `Quick an_ended_probe_names_what_ended
        ; Alcotest.test_case "cut and headerless files are refused" `Quick cut_files_are_refused
        ] )
    ; ( "score"
      , [ Alcotest.test_case "scores at the calibration bar" `Quick scores_at_the_bar
        ; Alcotest.test_case "stops below the bar" `Quick below_the_bar
        ; Alcotest.test_case "calibration refusals" `Quick calibration_refusals
        ; Alcotest.test_case "a leak counts" `Quick a_leak_counts
        ; Alcotest.test_case "verdict refusals" `Quick verdict_refusals
        ; Alcotest.test_case "turn refusals" `Quick turn_refusals
        ; Alcotest.test_case "writes are private and whole" `Quick writes_are_private_and_whole
        ] )
    ]
;;
