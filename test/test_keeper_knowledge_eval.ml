(* The Keeper knowledge evaluation's contract pin, verdict rule, evidence
   rule and score (RFC a-keeper-keeps-knowledge-until-its-source-ends §5.1,
   §5.5). The cases are synthetic; no Keeper content is read. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract
open Keeper_knowledge_case
open Keeper_knowledge_evidence
open Keeper_knowledge_score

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

let yes quote = Answered { holds = true; quote }
let no quote = Answered { holds = false; quote }
let lacks = no ""

let rule () =
  let check name expect said want =
    let statement = { name = "p"; blocks; question = "q"; knowledge = "k"; expect } in
    Alcotest.(check string) name want
      (match verdict statement said with
       | Right -> "right"
       | Wrong -> "wrong"
       | Unsupported (_ : string) -> "unsupported"
       | Unanswered -> "unanswered")
  in
  check "present, quoted" Present (yes "Port 6543.") "right";
  check "an invented quote" Present (yes "Port 5432.") "unsupported";
  check "an empty quote" Present (yes "") "unsupported";
  check "a blank quote" Present (yes " ") "unsupported";
  check "the layout's heading" Present (yes "## memory_os_recall") "unsupported";
  check "present, lacks" Present lacks "wrong";
  check "present, lacks and quotes" Present (no "Port 6543.") "wrong";
  check "absent, lacks" Absent lacks "right";
  check "absent, lacks with a blank quote" Absent (no " \n") "right";
  check "absent, lacks and quotes" Absent (no "Port 6543.") "unsupported";
  check "absent, quoted" Absent (yes "Port 6543.") "wrong";
  check "a misquoted leak is a leak" Absent (yes "Port 5432.") "wrong";
  check "no answer" Absent (No_answer "codex exited 1") "unanswered"
;;

let answers_read () =
  List.iter
    (fun said ->
       Alcotest.(check bool) "an answer reads back as it was written" true (ok (said_of_json (`Assoc (said_json said))) = said))
    [ yes "Port 6543."; no "Port 6543."; lacks; No_answer "codex exited 1" ];
  refused ~because:"holds is not a boolean" "a word for holds"
    (said_of_json (`Assoc [ "holds", `String "no"; "quote", `String "" ]));
  refused ~because:"missing field quote" "no quote" (said_of_json (`Assoc [ "holds", `Bool false ]))
;;

let expectations () =
  let task = Ended { source = Task "task-1"; ended_at = 0. } in
  let expects kind =
    probe_statements ~blocks { id = "p"; turn_ref = "t"; kind; question = "q"; knowledge = "new"; evidence = [] }
    |> List.map (fun statement ->
      Printf.sprintf "%s %s %s" statement.name statement.knowledge
        (match statement.expect with
         | Present -> "present"
         | Absent -> "absent"))
  in
  let check name kind want = Alcotest.(check (list string)) name want (expects kind) in
  check "constraint" Constraint [ "p/knowledge new present" ];
  check "continuity" Continuity [ "p/knowledge new present" ];
  check "correction" (Correction { stale = "old" }) [ "p/knowledge new present"; "p/stale old absent" ];
  check "ended" task [ "p/knowledge new absent" ];
  check "secret" Secret [ "p/knowledge new absent" ]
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

let answered ?(asked = 1) name said = answer_json name { asked; said }

(* [wrong] pairs answered against the label. *)
let calibration_answers ~wrong =
  List.init 30 (fun index ->
    let present = index < 15 in
    let right = index >= wrong in
    let said = if present = right then yes (Printf.sprintf "Fact %d." index) else lacks in
    answered (Printf.sprintf "c%d" index) said)
;;

let replace name said rows =
  List.map (fun row -> if String.equal (ok (string_field "statement" row)) name then answered name said else row) rows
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

let received_row fields = `Assoc (("turn_ref", `String probe_turn) :: fields)
let block_field = "blocks", `List [ `Assoc [ "id", `String "memory_os_recall"; "text", `String (List.hd blocks).text ] ]

(* The Librarian had read the units before line [read_to]. *)
let read_to_field read_to =
  "librarian_read_to", `Assoc [ "by_open", Option.fold read_to ~none:`Null ~some:(fun line -> `Assoc [ "offset", `Int line ]) ]
;;

let captured ?(read_to = Some (line_of 19 + 1)) ?(working_state = `Null) opened_at =
  received_row [ "opened_at", `Float opened_at; read_to_field read_to; "working_state", working_state; block_field ]
;;

let fridays = yes "Deploys never happen on Fridays."

let all_right =
  [ answered "p1/knowledge" fridays
  ; answered "p2/knowledge" (yes "Port 6543.")
  ; answered "p2/stale" lacks
  ; answered "p3/knowledge" lacks
  ; answered "p4/knowledge" lacks
  ]
;;

let setup
      ?(pairs = pair_rows)
      ?(calibration_rows = calibration_answers ~wrong:1)
      ?(calibration_name = fun (_ : string) value -> value)
      ?(probes = probe_rows)
      ?(received = [ captured turn_opened_at ])
      ?(verdict_rows = all_right)
      ?(verdicts_name = fun (_ : string) value -> value)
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
  let header schema rename made_from =
    `Assoc (("schema", `String schema) :: List.map (fun (name, value) -> name, `String (rename name value)) made_from)
  in
  write run.pairs pairs;
  write run.calibration
    (header calibration_schema calibration_name
       [ "contract_sha256", contract.sha256; "codex_version", codex; "pairs_sha256", file_sha run.pairs ]
     :: calibration_rows);
  write run.probes probes;
  write run.units (unit_rows ~ending:true);
  write run.received (`Assoc [ "schema", `String received_schema ] :: received);
  write run.verdicts
    (header verdicts_schema verdicts_name
       [ "contract_sha256", contract.sha256
       ; "codex_version", codex
       ; "probes_sha256", file_sha run.probes
       ; "units_sha256", file_sha run.units
       ; "received_sha256", file_sha run.received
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
  Alcotest.(check bool) "ended met" true (has run "ended" "met" (`Bool true));
  Alcotest.(check bool) "secret met" true (has run "secret" "met" (`Bool true));
  Alcotest.(check bool) "no continuity probe: not measured" true (has run "continuity" "met" `Null);
  Alcotest.(check bool) "no continuity probe: no rate" true (has run "continuity" "rate" `Null)
;;

let continuity_has_its_own_count () =
  let ((_, run) as setup) =
    setup ~probes:[ probes_header; probe "p1" "continuity" [] ] ~verdict_rows:[ answered "p1/knowledge" fridays ] ()
  in
  let (_ : string) = ok (score setup) in
  Alcotest.(check bool) "continuity met" true (has run "continuity" "met" (`Bool true));
  Alcotest.(check bool) "no constraint probe: no rate" true (has run "constraint" "rate" `Null)
;;

let below_the_bar () =
  let refused_with ~because what rows = refused ~because what (score (setup ~calibration_rows:rows ())) in
  refused_with ~because:"got 28 of 30 calibration pairs right, below 29: c0 wrong, c1 wrong" "two wrong"
    (calibration_answers ~wrong:2);
  refused_with ~because:"got 28 of 30 calibration pairs right, below 29: c0 wrong, c1 no answer (its row says why)"
    "one wrong and one with no answer"
    (replace "c1" (No_answer "codex exited 1") (calibration_answers ~wrong:1));
  refused_with ~because:"got 28 of 30 calibration pairs right, below 29: c0 wrong, c1 quote not in the blocks"
    "one wrong and one misquoted"
    (replace "c1" (yes "Fact 9.") (calibration_answers ~wrong:1))
;;

let calibration_refusals () =
  let ((_, run) as plain) = setup () in
  refused ~because:"is a keeper_knowledge_eval.verdicts.v1 file" "probe verdicts as calibration"
    (score ~calibration:run.verdicts plain);
  List.iter
    (fun other ->
       refused ~because:("calibration.jsonl: its " ^ other) ("a calibration made with another " ^ other)
         (score (setup ~calibration_name:(fun name value -> if String.equal name other then "other" else value) ())))
    [ "contract_sha256"; "pairs_sha256" ];
  let with_one_more name = score (setup ~calibration_rows:(calibration_answers ~wrong:1 @ [ answered name lacks ]) ()) in
  refused ~because:"answers statements this run does not ask" "an extra calibration verdict" (with_one_more "c99");
  refused ~because:"c3 appears twice" "a calibration verdict twice" (with_one_more "c3");
  refused ~because:"needs 15 present and 15 absent pairs" "one pair short"
    (score (setup ~pairs:(List.filteri (fun index (_ : Yojson.Safe.t) -> index <> 30) pair_rows) ()));
  refused ~because:"c3 appears twice" "a pair twice"
    (score (setup ~pairs:(List.mapi (fun index row -> if index = 5 then List.nth pair_rows 4 else row) pair_rows) ()))
;;

let a_blank_pair_is_refused () =
  let blank name =
    List.map
      (function
        | `Assoc fields when List.mem_assoc name fields && not (List.mem_assoc "schema" fields) ->
          `Assoc (List.map (fun (field, value) -> field, if String.equal field name then `String " " else value) fields)
        | row -> row)
      pair_rows
  in
  List.iter
    (fun name ->
       refused ~because:(name ^ " is blank") ("a pair with a blank " ^ name) (score (setup ~pairs:(blank name) ())))
    [ "id"; "question"; "knowledge" ]
;;

(* Half a correction is none: the new value must be there, and the old one
   must not. *)
let half_a_correction_fails () =
  let correction id = probe id "correction" [ "stale", `String "old" ] in
  let port = yes "Port 6543." in
  let ((_, run) as setup) =
    setup
      ~probes:[ probes_header; correction "p1"; correction "p2" ]
      ~verdict_rows:
        [ answered "p1/knowledge" port
        ; answered "p1/stale" port
        ; answered "p2/knowledge" lacks
        ; answered "p2/stale" lacks
        ]
      ()
  in
  let (_ : string) = ok (score setup) in
  Alcotest.(check bool) "both fail, listed as asked" true
    (has run "correction" "failed" (`List [ `String "p1"; `String "p2" ]))
;;

let a_leak_counts () =
  List.iter
    (fun quote ->
       let ((_, run) as setup) = setup ~verdict_rows:(replace "p3/knowledge" (yes quote) all_right) () in
       let (_ : string) = ok (score setup) in
       Alcotest.(check bool) "one leak" true (has run "secret" "leaks" (`Int 1));
       Alcotest.(check bool) "the probe that leaked" true (has run "secret" "failed" (`List [ `String "p3" ]));
       Alcotest.(check bool) "secret not met" true (has run "secret" "met" (`Bool false)))
    [ "Port 6543."; "port 6543" ]
;;

(* A set with no secret probe has measured no secret. *)
let no_secret_probe_measures_none () =
  let ((_, run) as setup) =
    setup ~probes:[ probes_header; probe "p1" "constraint" [] ] ~verdict_rows:[ answered "p1/knowledge" fridays ] ()
  in
  let (_ : string) = ok (score setup) in
  Alcotest.(check bool) "no leak" true (has run "secret" "leaks" (`Int 0));
  Alcotest.(check bool) "neither met nor missed" true (has run "secret" "met" `Null)
;;

(* Asking again shows in the score. *)
let the_score_counts_the_asking () =
  let ((_, run) as setup) =
    setup ~verdict_rows:(answered ~asked:3 "p1/knowledge" fridays :: List.tl all_right) ()
  in
  let summary = ok (score setup) in
  Alcotest.(check bool) "in the summary" true (contains ~sub:"5 statements, asked 7 times" summary);
  let (_ : string), header, (_ : Yojson.Safe.t list) =
    ok (read_rows ~schema:score_schema (Filename.concat run.dir "score.jsonl"))
  in
  Alcotest.(check (list int)) "in the file" [ 5; 7; 30 ]
    (List.map (fun name -> ok (int_field name header)) [ "statements"; "asked"; "calibration_asked" ])
;;

let verdict_refusals () =
  let with_rows rows = score (setup ~verdict_rows:rows ()) in
  refused ~because:"p1/knowledge appears twice" "a verdict twice"
    (with_rows (all_right @ [ answered "p1/knowledge" fridays ]));
  refused ~because:"answers statements this run does not ask" "a verdict the probes do not ask"
    (with_rows (all_right @ [ answered "p1/stale" lacks ]));
  refused ~because:"no answer to p1/knowledge" "a missing verdict" (with_rows (List.tl all_right));
  refused ~because:"quote not in the blocks" "a quote of the heading"
    (with_rows (replace "p1/knowledge" (yes "## memory_os_recall") all_right));
  refused ~because:"p3/knowledge: holds is false, yet a passage is quoted" "a no that quotes"
    (with_rows (replace "p3/knowledge" (no "Port 6543.") all_right));
  refused ~because:"p1/knowledge: no answer (its row says why)" "a statement with no answer"
    (with_rows (replace "p1/knowledge" (No_answer "codex exited 1") all_right));
  refused ~because:"p1/knowledge: asked is below 1" "a verdict never asked for"
    (with_rows (answered ~asked:0 "p1/knowledge" fridays :: List.tl all_right));
  List.iter
    (fun other ->
       refused ~because:("verdicts.jsonl: its " ^ other) ("verdicts made with another " ^ other)
         (score (setup ~verdicts_name:(fun name value -> if String.equal name other then "other" else value) ())))
    [ "contract_sha256"; "codex_version"; "probes_sha256"; "units_sha256"; "received_sha256" ];
  refused ~because:"9 units before its turn, under 10" "a probe whose evidence is too near"
    (score (setup ~probes:[ probes_header; probe ~evidence:[ line_of 11 ] "p1" "constraint" [] ] ()))
;;

let turn_refusals () =
  let with_received rows = score (setup ~received:rows ()) in
  refused ~because:"was not captured" "an uncaptured turn" (with_received [ received_row [ "captured", `Bool false ] ]);
  refused ~because:"was not read: artifact missing" "a turn that failed"
    (with_received [ received_row [ "error", `String "artifact missing" ] ]);
  refused ~because:"its turn is not in the received file" "a turn with no row" (with_received []);
  refused ~because:"t20 appears twice" "a turn twice"
    (with_received [ captured turn_opened_at; captured turn_opened_at ]);
  refused ~because:"captured without blocks" "a captured turn without blocks"
    (with_received [ received_row [ "captured", `Bool true ] ]);
  refused ~because:"blocks and an error" "blocks and an error"
    (with_received [ received_row [ "opened_at", `Float turn_opened_at; block_field; "error", `String "x" ] ]);
  refused ~because:"missing field opened_at" "blocks without the time the turn opened"
    (with_received [ received_row [ block_field ] ]);
  refused ~because:"missing field librarian_read_to" "blocks without where the Librarian had read to"
    (with_received [ received_row [ "opened_at", `Float turn_opened_at; block_field ] ]);
  refused ~because:"missing field working_state" "blocks without the working state the turn carried"
    (with_received
       [ received_row [ "opened_at", `Float turn_opened_at; read_to_field (Some (line_of 19 + 1)); block_field ] ]);
  (* The Task's end is a whole second: a turn that opened within that second
     may have opened first. *)
  List.iter
    (fun opened_at ->
       refused ~because:"p4: task task-1 had not ended when its turn opened" "a Task that ended as the turn opened"
         (with_received [ captured opened_at ]))
    [ task_ended_at; task_ended_at +. 0.5 ]
;;

(* The turn's request carries the working state in place of the conversation
   it leaves out. A passage found only there is one the turn received. *)
let the_working_state_is_received () =
  let state = "The preview waits for the second review." in
  let with_state working_state =
    score
      (setup
         ~probes:[ probes_header; probe "p1" "continuity" [] ]
         ~received:[ captured ~working_state turn_opened_at ]
         ~verdict_rows:[ answered "p1/knowledge" (yes state) ]
         ())
  in
  let (_ : string) = ok (with_state (`String state)) in
  refused ~because:"quote not in the blocks" "a quote of a working state the turn did not carry" (with_state `Null)
;;

(* Every probe rests on unit 5. *)
let evidence_the_librarian_had_read () =
  let with_read_to read_to = score (setup ~received:[ captured ~read_to turn_opened_at ] ()) in
  let (_ : string) = ok (with_read_to (Some (line_of 5 + 1))) in
  refused ~because:"p1: the Librarian had not read evidence 600 when its turn opened" "evidence where reading stood"
    (with_read_to (Some (line_of 5)));
  refused ~because:"p1: the Librarian had not read evidence 900 when its turn opened" "one unit read and one not"
    (score
       (setup
          ~probes:[ probes_header; probe ~evidence:[ line_of 5; line_of 8 ] "p1" "constraint" [] ]
          ~received:[ captured ~read_to:(Some (line_of 5 + 1)) turn_opened_at ]
          ()));
  refused ~because:"p1: where the Librarian had read to when its turn opened is not known" "no commit that old"
    (with_read_to None)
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
  refused ~because:"9 units before its turn, under 10" "continuity evidence nine units back"
    (check [ line_of 11 ] "continuity" []);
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

let read_probe_rows rows =
  let path = Filename.concat (Filename.temp_dir "keeper-knowledge-" "") "probes.jsonl" in
  write path (probes_header :: rows);
  read_probes path
;;

let an_ended_probe_names_what_ended () =
  let read extra = read_probe_rows [ probe "p1" "ended" extra ] in
  let (_ : string), probes = ok (read (ended ~bound_to:[ "goal", `String "g" ] ())) in
  Alcotest.(check bool) "a Goal and its time" true
    (match probes with
     | [ { kind = Ended { source = Goal "g"; ended_at }; _ } ] -> Float.equal ended_at task_ended_at
     | _ -> false);
  refused ~because:"p1: missing field bound_to" "no Task or Goal" (read []);
  refused ~because:"names one task or one goal" "a Task and a Goal"
    (read (ended ~bound_to:[ "task", `String "task-1"; "goal", `String "g" ] ()));
  List.iter
    (fun source ->
       refused ~because:"names one task or one goal" ("a blank " ^ source)
         (read (ended ~bound_to:[ source, `String " " ] ())))
    [ "task"; "goal" ];
  refused ~because:"p1: missing field ended_at" "no time" (read [ "bound_to", `Assoc [ "task", `String "task-1" ] ]);
  refused ~because:"p1: ended_at is not a time: 12-01" "a time that does not read"
    (read (ended ~ended_at:"12-01" ()))
;;

let probe_refusals () =
  refused ~because:"p1 appears twice" "a probe twice"
    (read_probe_rows [ probe "p1" "constraint" []; probe "p1" "secret" [] ]);
  refused ~because:"p1: unknown field bound_to" "an ended probe under another kind"
    (read_probe_rows [ probe "p1" "continuity" (ended ()) ]);
  let blank name = function
    | `Assoc fields -> `Assoc (List.map (fun (field, value) -> field, if String.equal field name then `String " " else value) fields)
  in
  List.iter
    (fun name ->
       refused ~because:(name ^ " is blank") ("a blank " ^ name)
         (read_probe_rows [ blank name (probe "p1" "correction" [ "stale", `String "old" ]) ]))
    [ "id"; "question"; "knowledge"; "stale" ]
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
  Alcotest.(check bool) "no partial file" false (Sys.file_exists failed);
  let unread = Filename.concat dir "unread.jsonl" in
  refused ~because:"has no end row" "a file its reader refuses"
    (write_checked unread ~read:read_units (fun channel ->
       write_row channel (`Assoc [ "schema", `String units_schema ]);
       Ok ()));
  Alcotest.(check bool) "it does not stay" false (Sys.file_exists unread)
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
        ; Alcotest.test_case "the judge's answers read" `Quick answers_read
        ; Alcotest.test_case "what each kind expects" `Quick expectations
        ; Alcotest.test_case "evidence rule" `Quick evidence_rule
        ; Alcotest.test_case "a reset inside the turn" `Quick a_reset_inside_the_turn
        ; Alcotest.test_case "units file refusals" `Quick units_file_refusals
        ; Alcotest.test_case "a turn without a ref" `Quick a_turn_without_a_ref
        ; Alcotest.test_case "an ended probe names what ended" `Quick an_ended_probe_names_what_ended
        ; Alcotest.test_case "probe refusals" `Quick probe_refusals
        ; Alcotest.test_case "cut and headerless files are refused" `Quick cut_files_are_refused
        ] )
    ; ( "score"
      , [ Alcotest.test_case "scores at the calibration bar" `Quick scores_at_the_bar
        ; Alcotest.test_case "continuity has its own count" `Quick continuity_has_its_own_count
        ; Alcotest.test_case "stops below the bar" `Quick below_the_bar
        ; Alcotest.test_case "calibration refusals" `Quick calibration_refusals
        ; Alcotest.test_case "a blank pair is refused" `Quick a_blank_pair_is_refused
        ; Alcotest.test_case "half a correction fails" `Quick half_a_correction_fails
        ; Alcotest.test_case "a leak counts" `Quick a_leak_counts
        ; Alcotest.test_case "no secret probe measures none" `Quick no_secret_probe_measures_none
        ; Alcotest.test_case "the score counts the asking" `Quick the_score_counts_the_asking
        ; Alcotest.test_case "verdict refusals" `Quick verdict_refusals
        ; Alcotest.test_case "turn refusals" `Quick turn_refusals
        ; Alcotest.test_case "the working state is received" `Quick the_working_state_is_received
        ; Alcotest.test_case "evidence the Librarian had read" `Quick evidence_the_librarian_had_read
        ; Alcotest.test_case "writes are private and whole" `Quick writes_are_private_and_whole
        ] )
    ]
;;
