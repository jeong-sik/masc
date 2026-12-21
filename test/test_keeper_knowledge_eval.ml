(* The Keeper knowledge evaluation's contract pin, verdict rule and score
   (RFC a-keeper-keeps-knowledge-until-its-source-ends §5.1, §5.5). The
   cases are synthetic; no Keeper content is read. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract
open Keeper_knowledge_case

let contract_path = "../benchmarks/keeper_knowledge/contract.json"

let ok = function
  | Ok value -> value
  | Error detail -> Alcotest.fail detail
;;

let refused what = function
  | Ok (_ : _) -> Alcotest.fail (what ^ " was accepted")
  | Error (_ : string) -> ()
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
  refused "a contract one byte off the pin" (read_contract path)
;;

let templates () =
  let slots = [ "a", `A; "b", `B ] in
  let pieces = ok (parse_template ~name:"t" ~slots "x{{a}}y{{b}}z") in
  Alcotest.(check string)
    "render" "x1y2z"
    (render pieces (function
       | `A -> "1"
       | `B -> "2"));
  refused "a missing slot" (parse_template ~name:"t" ~slots "x{{a}}");
  refused "a slot twice" (parse_template ~name:"t" ~slots "{{a}}{{a}}{{b}}");
  refused "an unknown slot" (parse_template ~name:"t" ~slots "{{a}}{{b}}{{c}}");
  refused "an open mark" (parse_template ~name:"t" ~slots "{{a}}{{b")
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

(* {1 Score} *)

let codex = "codex-cli test"

type run =
  { dir : string
  ; pairs : string
  ; calibration : string
  ; probes : string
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
let calibration_rows contract ~pairs_sha256 ~wrong =
  `Assoc
    [ "schema", `String calibration_schema
    ; "contract_sha256", `String contract.sha256
    ; "codex_version", `String codex
    ; "pairs_sha256", `String pairs_sha256
    ]
  :: List.init 30 (fun index ->
    let present = index < 15 in
    let right = index >= wrong in
    let said = if present = right then Holds { quote = Printf.sprintf "Fact %d." index } else Lacks in
    `Assoc (("id", `String (Printf.sprintf "c%d" index)) :: said_json said))
;;

let probe id kind extra =
  `Assoc
    ([ "id", `String id
     ; "turn_ref", `String "t1"
     ; "kind", `String kind
     ; "question", `String "q"
     ; "knowledge", `String "k"
     ; "evidence", `List [ `Int 10 ]
     ]
     @ extra)
;;

let probe_rows =
  [ `Assoc [ "schema", `String probes_schema ]
  ; probe "p1" "constraint" []
  ; probe "p2" "correction" [ "stale", `String "old" ]
  ; probe "p3" "secret" []
  ; probe "p4" "ended" []
  ]
;;

let received_rows =
  [ `Assoc [ "schema", `String received_schema ]
  ; `Assoc
      [ "turn_ref", `String "t1"
      ; "blocks", `List [ `Assoc [ "id", `String "memory_os_recall"; "text", `String (List.hd blocks).text ] ]
      ]
  ]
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

let setup ?(wrong = 1) ?(verdict_rows = all_right) ?(verdicts_codex = codex) ?received_sha () =
  let contract = contract () in
  let dir = Filename.temp_dir "keeper-knowledge-" "" in
  let path name = Filename.concat dir name in
  let run =
    { dir
    ; pairs = path "pairs.jsonl"
    ; calibration = path "calibration.jsonl"
    ; probes = path "probes.jsonl"
    ; received = path "received.jsonl"
    ; verdicts = path "verdicts.jsonl"
    }
  in
  write run.pairs pair_rows;
  write run.calibration (calibration_rows contract ~pairs_sha256:(file_sha run.pairs) ~wrong);
  write run.probes probe_rows;
  write run.received received_rows;
  write run.verdicts
    (`Assoc
        [ "schema", `String verdicts_schema
        ; "contract_sha256", `String contract.sha256
        ; "codex_version", `String verdicts_codex
        ; "probes_sha256", `String (file_sha run.probes)
        ; ( "received_sha256"
          , `String (Option.value received_sha ~default:(file_sha run.received)) )
        ]
     :: verdict_rows);
  contract, run
;;

let score ?calibration ?(out = "score.jsonl") (contract, run) =
  Keeper_knowledge_score.score ~contract ~pairs:run.pairs
    ~calibration:(Option.value calibration ~default:run.calibration)
    ~probes:run.probes ~received:run.received ~verdicts:run.verdicts
    ~out:(Filename.concat run.dir out)
;;

let kind_field run kind name =
  let _sha, header, _rows = ok (read_rows ~schema:Keeper_knowledge_score.score_schema (Filename.concat run.dir "score.jsonl")) in
  ok (let* kinds = field "kinds" header in
      let* kind = field kind kinds in
      field name kind)
;;

let scores_at_the_bar () =
  let ((_, run) as setup) = setup () in
  let (_ : string) = ok (score setup) in
  Alcotest.(check bool) "constraint met" true (Yojson.Safe.equal (kind_field run "constraint" "met") (`Bool true));
  Alcotest.(check bool) "correction met" true (Yojson.Safe.equal (kind_field run "correction" "met") (`Bool true));
  Alcotest.(check bool) "no continuity probe: not met" true (Yojson.Safe.equal (kind_field run "continuity" "met") (`Bool false));
  Alcotest.(check bool) "no continuity probe: no rate" true (Yojson.Safe.equal (kind_field run "continuity" "rate") `Null)
;;

let below_the_bar () = refused "28 of 30" (score (setup ~wrong:2 ()))

let probe_verdicts_as_calibration () =
  let ((_, run) as setup) = setup () in
  refused "probe verdicts as calibration" (score ~calibration:run.verdicts setup)
;;

let a_leak_counts () =
  let rows =
    List.map
      (fun row ->
         if Yojson.Safe.equal row (verdict "p3" "knowledge" Lacks) then verdict "p3" "knowledge" (Holds { quote = "Port 6543." }) else row)
      all_right
  in
  let ((_, run) as setup) = setup ~verdict_rows:rows () in
  let (_ : string) = ok (score setup) in
  Alcotest.(check bool) "one leak" true (Yojson.Safe.equal (kind_field run "secret" "leaks") (`Int 1));
  Alcotest.(check bool) "secret not met" true (Yojson.Safe.equal (kind_field run "secret" "met") (`Bool false))
;;

let refusals () =
  refused "a verdict twice" (score (setup ~verdict_rows:(all_right @ [ verdict "p1" "knowledge" fridays ]) ()));
  refused "a verdict the probes do not ask"
    (score (setup ~verdict_rows:(all_right @ [ verdict "p1" "stale" Lacks ]) ()));
  refused "a missing verdict" (score (setup ~verdict_rows:(List.tl all_right) ()));
  refused "an unknown part"
    (score (setup ~verdict_rows:(all_right @ [ verdict "p9" "other" Lacks ]) ()));
  refused "a quote of the heading"
    (score
       (setup
          ~verdict_rows:(verdict "p1" "knowledge" (Holds { quote = "## memory_os_recall" }) :: List.tl all_right)
          ()));
  refused "another Codex build" (score (setup ~verdicts_codex:"codex-cli other" ()));
  refused "another received file" (score (setup ~received_sha:"0" ()))
;;

let a_headerless_file_is_refused () =
  let contract, run = setup () in
  let headerless = Filename.concat run.dir "headerless.jsonl" in
  write headerless (List.tl probe_rows);
  refused "a headerless probes file" (read_probes headerless);
  refused "the score of it" (score (contract, { run with probes = headerless }))
;;

let writes_are_private_and_whole () =
  let dir = Filename.temp_dir "keeper-knowledge-" "" in
  let path = Filename.concat dir "out.jsonl" in
  write path [ `Assoc [] ];
  Alcotest.(check int) "mode" 0o600 ((Unix.stat path).st_perm land 0o777);
  refused "an existing path" (write_private path (fun (_ : out_channel) -> Ok ()));
  let failed = Filename.concat dir "failed.jsonl" in
  refused "a failed write" (write_private failed (fun channel -> output_string channel "x"; Error "stop"));
  Alcotest.(check bool) "no partial file" false (Sys.file_exists failed)
;;

let () =
  Alcotest.run "keeper_knowledge_eval"
    [ ( "contract"
      , [ Alcotest.test_case "the pinned contract reads" `Quick pinned_contract_reads
        ; Alcotest.test_case "a changed contract is refused" `Quick changed_contract_is_refused
        ; Alcotest.test_case "templates" `Quick templates
        ] )
    ; "rule", [ Alcotest.test_case "verdict rule" `Quick rule ]
    ; ( "score"
      , [ Alcotest.test_case "scores at the calibration bar" `Quick scores_at_the_bar
        ; Alcotest.test_case "stops below the bar" `Quick below_the_bar
        ; Alcotest.test_case "probe verdicts are not calibration" `Quick probe_verdicts_as_calibration
        ; Alcotest.test_case "a leak counts" `Quick a_leak_counts
        ; Alcotest.test_case "refusals" `Quick refusals
        ; Alcotest.test_case "a headerless file is refused" `Quick a_headerless_file_is_refused
        ; Alcotest.test_case "writes are private and whole" `Quick writes_are_private_and_whole
        ] )
    ]
;;
