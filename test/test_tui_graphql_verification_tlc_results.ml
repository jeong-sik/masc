(** TUI GraphQL [Query.verificationTlcResults] contract tests.

    Exercises the exact query generated from
    [lib/masc_tui/protocol/verification_tlc_results_graphql.atd] against live
    [Masc.Graphql_api.handle_query] and decodes the server's JSON response
    through [Masc_tui_protocol.Wire_work.decode_verification_tlc_results]. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Wire_work = Masc_tui_protocol.Wire_work
module Tlc_query = Masc_tui_protocol.Verification_tlc_results_graphql_query

let temp_dir prefix =
  let dir = Filename.temp_file prefix "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path
  in
  try rm dir with _ -> ()

let write_file path contents =
  Out_channel.with_open_bin path (fun oc -> output_string oc contents)

let read_first_existing candidates =
  match List.find_opt Sys.file_exists candidates with
  | Some path -> In_channel.with_open_bin path In_channel.input_all
  | None ->
      Alcotest.failf "file not found in candidates: %s"
        (String.concat ", " candidates)

(* A selected field name counts only as a whole name: "category" and "status"
   are substrings of longer names, so a substring test would find them
   whether or not the field is selected. *)
let is_name_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true
  | _ -> false

let contains_name ~name text =
  let n = String.length name and len = String.length text in
  let rec at i =
    i + n <= len
    && ((String.equal (String.sub text i n) name
         && (i = 0 || not (is_name_char text.[i - 1]))
         && (i + n = len || not (is_name_char text.[i + n])))
        || at (i + 1))
  in
  n > 0 && at 0

let contains_substring ~needle haystack =
  let nlen = String.length needle and hlen = String.length haystack in
  let rec loop i =
    i + nlen <= hlen
    && (String.equal (String.sub haystack i nlen) needle || loop (i + 1))
  in
  nlen = 0 || loop 0

let test_generated_query_covers_atd_and_fits_get_budget () =
  Alcotest.(check bool)
    "path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query="
       Wire_work.verification_tlc_results_path);
  Alcotest.(check bool)
    "path well under the 7500-char GET limit" true
    (String.length Wire_work.verification_tlc_results_path < 7500);
  Alcotest.(check string)
    "operation_name" "TuiVerificationTlcResultsQuery" Tlc_query.operation_name;
  let atd =
    read_first_existing
      [ "../lib/masc_tui/protocol/verification_tlc_results_graphql.atd"
      ; "lib/masc_tui/protocol/verification_tlc_results_graphql.atd"
      ]
  in
  List.iter
    (fun tok ->
      Alcotest.(check bool)
        ("atd mentions " ^ tok) true
        (contains_name ~name:tok atd);
      Alcotest.(check bool)
        ("generated query selects " ^ tok) true
        (contains_name ~name:tok Tlc_query.query))
    [ "verificationTlcResults"
    ; "generatedAt"
    ; "resultsDir"
    ; "entries"
    ; "specName"
    ; "cfgName"
    ; "category"
    ; "status"
    ; "statesExplored"
    ; "distinctStates"
    ; "diameter"
    ; "lastRunAt"
    ; "violation"
    ; "logPath"
    ]

let with_env name value f =
  let saved = Sys.getenv_opt name in
  Unix.putenv name value;
  Fun.protect
    ~finally:(fun () -> Unix.putenv name (Option.value saved ~default:""))
    f

(* Two specs under [boundary] and [bug-models]: one clean log that passed,
   one buggy log that violated an invariant, and one cfg with no log. *)
let with_tlc_fixture f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir "test_tui_graphql_tlc_workspace_" in
  let specs = temp_dir "test_tui_graphql_tlc_specs_" in
  let logs = temp_dir "test_tui_graphql_tlc_logs_" in
  Fun.protect
    ~finally:(fun () ->
      List.iter cleanup_dir [ base_path; specs; logs ])
    (fun () ->
      let boundary = Filename.concat specs "boundary" in
      let bugs = Filename.concat specs "bug-models" in
      Unix.mkdir boundary 0o755;
      Unix.mkdir bugs 0o755;
      write_file (Filename.concat boundary "RuntimeStrategy.tla")
        "MODULE RuntimeStrategy\n";
      write_file (Filename.concat boundary "RuntimeStrategy.cfg")
        "SPECIFICATION Spec\n";
      write_file (Filename.concat boundary "RuntimeStrategy-buggy.cfg")
        "SPECIFICATION SpecBuggy\n";
      write_file (Filename.concat bugs "Overflow.tla") "MODULE Overflow\n";
      write_file (Filename.concat bugs "Overflow.cfg") "SPECIFICATION Spec\n";
      write_file
        (Filename.concat logs "tlc-RuntimeStrategy.log")
        "Model checking completed. No error has been found.\n\
         334 states generated, 330 distinct states found, 0 states left on \
         queue.\n\
         The depth of the complete state graph search is 14.\n";
      write_file
        (Filename.concat logs "tlc-RuntimeStrategy-buggy.log")
        "Error: Invariant SafetyInvariant is violated.\n\
         99 states generated, 42 distinct states found, 0 states left on \
         queue.\n";
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      with_env "MASC_SPECS_DIR" specs @@ fun () ->
      with_env "MASC_TLC_RESULTS_DIR" logs @@ fun () -> f ~config ~logs)

let run_generated_query ~config =
  let resp =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~query:Tlc_query.compact_query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  Yojson.Safe.from_string resp.body

let test_live_graphql_roundtrip_via_atdgen () =
  with_tlc_fixture @@ fun ~config ~logs ->
  let tlc =
    match
      Wire_work.decode_verification_tlc_results (run_generated_query ~config)
    with
    | Ok tlc -> tlc
    | Error msg -> Alcotest.failf "decode_verification_tlc_results: %s" msg
  in
  let entry cfg_name =
    match
      List.find_opt
        (fun (e : Wire_work.tlc_result_entry) -> String.equal e.cfg_name cfg_name)
        tlc.entries
    with
    | Some e -> e
    | None -> Alcotest.failf "no entry for %s" cfg_name
  in
  Alcotest.(check int) "one entry per cfg" 3 (List.length tlc.entries);
  Alcotest.(check (option string))
    "results_dir is the resolved logs directory"
    (Some (Unix.realpath logs)) tlc.results_dir;
  Alcotest.(check bool) "generatedAt is carried" true
    (String.trim tlc.updated_at <> "");
  let clean = entry "RuntimeStrategy.cfg" in
  Alcotest.(check string) "spec_name" "RuntimeStrategy" clean.spec_name;
  Alcotest.(check string) "category" "boundary" clean.category;
  Alcotest.(check string) "a clean log passed" "passed" clean.status;
  Alcotest.(check (option int)) "states" (Some 334) clean.states_explored;
  Alcotest.(check (option int)) "distinct" (Some 330) clean.distinct_states;
  Alcotest.(check (option int)) "diameter" (Some 14) clean.diameter;
  Alcotest.(check bool) "a read log has a run time" true
    (Option.is_some clean.last_run_at);
  Alcotest.(check bool) "a read log has a path" true
    (Option.is_some clean.log_path);
  let buggy = entry "RuntimeStrategy-buggy.cfg" in
  Alcotest.(check string) "a violated invariant" "violated" buggy.status;
  Alcotest.(check (option string))
    "the violation line reaches the row"
    (Some "Error: Invariant SafetyInvariant is violated.") buggy.violation;
  let missing = entry "Overflow.cfg" in
  Alcotest.(check string) "no log is not_run" "not_run" missing.status;
  Alcotest.(check (option int)) "no log has no states" None
    missing.states_explored;
  Alcotest.(check (option string)) "no log has no run time" None
    missing.last_run_at

(* The answer a server would send for one entry; each case changes one field. *)
let answer ?(spec_name = "Spec") ?(status = "PASSED") () =
  Yojson.Safe.from_string
    (Printf.sprintf
       {|{"data":{"verificationTlcResults":{"generatedAt":"2026-12-10T00:00:00Z","resultsDir":null,"entries":[{"specName":%s,"cfgName":"Spec.cfg","category":"boundary","status":%s,"statesExplored":null,"distinctStates":null,"diameter":null,"lastRunAt":null,"violation":null,"logPath":null}]}}}|}
       (Yojson.Safe.to_string (`String spec_name))
       (Yojson.Safe.to_string (`String status)))

let check_rejected label json =
  match Wire_work.decode_verification_tlc_results json with
  | Ok _ -> Alcotest.failf "%s: expected an error" label
  | Error _ -> ()

let test_a_malformed_answer_is_rejected () =
  (match Wire_work.decode_verification_tlc_results (answer ()) with
   | Ok tlc ->
       Alcotest.(check (list string))
         "a well-formed answer decodes" [ "passed" ]
         (List.map (fun (e : Wire_work.tlc_result_entry) -> e.status) tlc.entries)
   | Error msg -> Alcotest.failf "a well-formed answer: %s" msg);
  check_rejected "a status the schema does not name" (answer ~status:"pass" ());
  check_rejected "a blank spec name" (answer ~spec_name:"  " ());
  match
    Wire_work.decode_verification_tlc_results
      (Yojson.Safe.from_string
         {|{"errors":[{"message":"Forbidden: CanReadState required"}],"data":null}|})
  with
  | Ok _ -> Alcotest.fail "a GraphQL error must not decode as an empty list"
  | Error msg ->
      Alcotest.(check bool)
        "the GraphQL error reaches the TUI" true
        (contains_substring ~needle:"Forbidden" msg)

let () =
  let open Alcotest in
  run "Tui_graphql_verification_tlc_results"
    [ ( "query"
      , [ test_case "generated query covers ATD fields and fits GET budget"
            `Quick test_generated_query_covers_atd_and_fits_get_budget
        ] )
    ; ( "roundtrip"
      , [ test_case "live Graphql_api verificationTlcResults decodes via atdgen"
            `Quick test_live_graphql_roundtrip_via_atdgen
        ] )
    ; ( "decode"
      , [ test_case "a malformed answer is rejected" `Quick
            test_a_malformed_answer_is_rejected
        ] )
    ]
