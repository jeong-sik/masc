open Alcotest
open Test_runtime_config_validity_fixture

(* [lsp.servers] names the command that starts a language's server. The
   language is a closed sum in the client, so a key that names none is a
   typo the operator should hear about at load; a value that is not the
   executable and its arguments cannot start anything. *)
let lsp_probe_config tail =
  "[providers.probe]\nprotocol = \"openai-compatible-http\"\n\
   endpoint = \"http://127.0.0.1:1/v1\"\n"
  ^ tail

let error_messages (errors : Runtime_toml.parse_error list) =
  String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors)

let test_lsp_servers_reads_a_command_per_language () =
  match
    Runtime_toml.parse_string
      (lsp_probe_config
         "[lsp.servers]\npython = [\"pyright-langserver\", \"--stdio\"]\nocaml = [\"ocamllsp\"]\n")
  with
  | Error errors -> failf "two servers must parse: %s" (error_messages errors)
  | Ok config ->
    check
      (list (pair string (pair string (list string))))
      "each entry is the executable and its argv, in the order written"
      [ ("python", ("pyright-langserver", [ "pyright-langserver"; "--stdio" ]))
      ; ("ocaml", ("ocamllsp", [ "ocamllsp" ]))
      ]
      config.Runtime_schema.lsp_servers
;;

(* A complete workspace policy with two explicitly named servers. *)
let system_one_table =
  "[system_one]\nenabled = false\n\
   destinations = [\n\
   \  { endpoint = \"http://127.0.0.1:9/judge\", model = \"primary-v1\", api_key_env = \"MASC_TEST_DECISION_KEY\" },\n\
   \  { endpoint = \"http://127.0.0.1:9/reserve\", model = \"reserve-model\", api_key_env = \"MASC_TEST_RESERVE_KEY\" },\n\
   ]\n\
   board_attention = false\nboard_attention_confidence_floor = 0.45\n\
   context_review = true\nskill_applicability = true\n\
   excluded_keepers = [\"workplace-chat-context-collector\", \"other\"]\n"
;;

let system_one_document text =
  match Otoml.Parser.from_string_result text with
  | Ok document -> document
  | Error detail -> failf "the fixture must parse: %s" detail
;;

(* Two ways into the same values: a runtime.toml without the table, and the
   build file's own table read as a present one. The second also proves that
   table writes every key, since it may read no other file. *)
let test_system_one_absent_is_the_shipped_table () =
  let shipped_document =
    match Shipped_runtime_toml.document () with
    | Ok document -> document
    | Error detail -> failf "this build's runtime.toml must parse: %s" detail
  in
  match
    ( Runtime_toml.parse_string (lsp_probe_config "")
    , Runtime_toml.parse_system_one
        ~shipped:(fun () -> Error "a table that writes every key reads no other file")
        shipped_document )
  with
  | Error errors, (Ok _ | Error _) -> failf "no [system_one] must parse: %s" (error_messages errors)
  | Ok _, Error errors ->
    failf "this build's [system_one] must write every key: %s" (error_messages errors)
  | Ok config, Ok shipped ->
    check bool "a fresh workspace grants no decision recipients" true
      (shipped.default_route = None && shipped.routes = []);
    check bool "the values of this build's [system_one]" true
      (Runtime_schema.equal_system_one shipped config.Runtime_schema.system_one)
;;

let test_system_one_reads_the_whole_table () =
  match Runtime_toml.parse_string (lsp_probe_config system_one_table) with
  | Error errors -> failf "the table must parse: %s" (error_messages errors)
  | Ok config ->
    let t = config.Runtime_schema.system_one in
    check bool "enabled" false t.Runtime_schema.lane_enabled;
    let first, rest = Masc_test_deps.decision_servers t in
    check string "first endpoint" "http://127.0.0.1:9/judge" first.Runtime_schema.endpoint;
    check string "first model" "primary-v1" first.Runtime_schema.model;
    check string "first key variable" "MASC_TEST_DECISION_KEY" first.Runtime_schema.api_key_env;
    (match rest with
     | [ second ] ->
       check string "second endpoint" "http://127.0.0.1:9/reserve" second.Runtime_schema.endpoint;
       check string "second model" "reserve-model" second.Runtime_schema.model;
       check string "second key variable" "MASC_TEST_RESERVE_KEY" second.Runtime_schema.api_key_env
     | _ -> failf "two destinations, in order; got %d after the first" (List.length rest));
    check bool "board_attention" false t.Runtime_schema.board_attention;
    check (float 0.0) "board_attention_confidence_floor" 0.45
      t.Runtime_schema.board_attention_confidence_floor;
    check bool "Context review enabled" true t.Runtime_schema.context_review;
    check bool "Skill applicability enabled" true t.Runtime_schema.skill_applicability;
    check (list string) "excluded keepers, in order"
      [ "workplace-chat-context-collector"; "other" ]
      t.Runtime_schema.excluded_keepers
;;

let test_system_one_reads_destinations_written_as_table_headers () =
  let tail =
    "[[system_one.destinations]]\nendpoint = \"http://127.0.0.1:9/judge\"\nmodel = \"primary-v1\"\n\
     api_key_env = \"MASC_TEST_DECISION_KEY\"\n\
     [[system_one.destinations]]\nendpoint = \"http://127.0.0.1:9/reserve\"\n\
     model = \"reserve-model\"\napi_key_env = \"MASC_TEST_RESERVE_KEY\"\n"
  in
  match Runtime_toml.parse_string (lsp_probe_config tail) with
  | Error errors -> failf "table headers must parse: %s" (error_messages errors)
  | Ok config ->
    let first, rest = Masc_test_deps.decision_servers config.Runtime_schema.system_one in
    check string "first endpoint" "http://127.0.0.1:9/judge" first.Runtime_schema.endpoint;
    check (list string) "the rest, in order" [ "http://127.0.0.1:9/reserve" ]
      (List.map (fun (d : Runtime_schema.system_one_destination) -> d.endpoint) rest)
;;

let has_substring haystack needle =
  let n = String.length needle and h = String.length haystack in
  let rec go i = i + n <= h && (String.sub haystack i n = needle || go (i + 1)) in
  n = 0 || go 0
;;

let system_one_rejects ~what tail expected =
  match Runtime_toml.parse_string (lsp_probe_config tail) with
  | Ok _ -> failf "%s must not parse" what
  | Error errors ->
    let messages = error_messages errors in
    if not (has_substring messages expected)
    then failf "%s: expected %S in %S" what expected messages
;;

let test_system_one_refuses_invalid_routes () =
  let destination =
    {|{ endpoint = "https://decisions.example/v1", model = "pick", api_key_env = "PICK_KEY" }|}
  in
  let check_refused (input, path) =
    match Runtime_toml.parse_string (lsp_probe_config input) with
    | Ok _ -> failf "invalid configuration accepted at %s" path
    | Error errors ->
      if not (List.exists (fun (error : Runtime_toml.parse_error) -> String.equal error.path path) errors)
      then failf "expected error at %s, got %s" path (error_messages errors)
  in
  List.iter check_refused
    [ "[system_one]\nroutes = true", "system_one.routes"
    ; "[system_one]\norder = \"missing\"", "system_one.order"
    ; "[system_one]\norder = \"chosen\"\ndestinations = [" ^ destination ^ "]", "system_one.order"
    ; "[system_one.routes]\ncontext_review = \"missing\"", "system_one.routes.context_review"
    ; "[system_one.routes]\ncontext_review = \"  \"", "system_one.routes.context_review"
    ; "[system_one.routes]\ncontex_review = [" ^ destination ^ "]", "system_one.routes.contex_review"
    ; "[system_one.routes]\nboard_attention = []", "system_one.routes.board_attention"
    ; "[system_one.routes]\nskill_applicability = 1", "system_one.routes.skill_applicability"
    ; "[system_one.routes]\nboard_attention = [" ^ destination ^ "," ^ destination ^ "]",
      "system_one.routes.board_attention[1]"
    ; "[system_one.routes]\ncontext_review = [{ endpoint = \"https://example.org\", model = \"pick\" }]",
      "system_one.routes.context_review[0].api_key_env"
    ; "[decision_service]\nexcluded_keepers = [\"private\"]\n[system_one]\nenabled = true", "decision_service"
    ]
;;

(* The v0.93.1 and v0.94.0 defaults also include a disabled selection
   switch. Renaming the table alone must not pass the restart guard. *)
let test_restart_checks_the_model_reader_before_replacing () =
  let current = Fs_compat.load_file (Filename.concat (repo_root ()) "config/runtime.toml") in
  let old_settings table =
    String_util.replace_substring ~needle:"[system_one]"
      ~by:(table ^ "\nworkspace_memory_selection_enabled = false") current in
  let check_replacement text =
    with_temp_runtime_toml text (fun config_path ->
      let before = Runtime.runtime_state () in
      let result = Runtime_model_catalog_boot.check_replacement ~config_path in
      check bool "restart preflight publishes nothing" true (Runtime.runtime_state () == before);
      result)
  in
  List.iter (fun text -> match check_replacement text with
    | Error _ -> ()
    | Ok () -> fail "restart would shut down a workspace the replacement cannot load")
    [ String_util.replace_substring ~needle:"[system_one]" ~by:"[decision_service]" current
    ; old_settings "[typesafeai]"
    ; old_settings "[system_one]"
    ];
  List.iter (fun text -> match check_replacement text with
    | Ok () -> ()
    | Error detail -> failf "valid workspace or initial setup blocked: %s" detail)
    [ current; "[system_one]\nenabled = false\n" ]
;;

let test_system_one_reports_independent_errors () =
  let input =
    {|[system_one]
workspace_memory_selection_enabled = false
enabled = 1
destinations = [{ endpoint = "http://127.0.0.1:9/decision" }]
[system_one.routes]
workspace_memory_selection = [{ endpoint = "http://127.0.0.1:9/pick", model = "pick", api_key_env = "PICK_KEY" }]
|} in
  match Runtime_toml.parse_string (lsp_probe_config input) with
  | Ok _ -> fail "unknown switches and incomplete destinations must block startup"
  | Error errors ->
    let paths = List.map (fun (error : Runtime_toml.parse_error) -> error.path) errors in
    List.iter (fun path ->
      if not (List.mem path paths) then failf "missing %s in %s" path (error_messages errors))
      [ "system_one.workspace_memory_selection_enabled"; "system_one.enabled"
      ; "system_one.destinations[0].model"; "system_one.destinations[0].api_key_env"
      ; "system_one.routes.workspace_memory_selection" ]
;;

let test_system_one_refuses_a_stray_key () =
  system_one_rejects ~what:"a stray [system_one] key"
    "[system_one]\nabsorb_gate = true\n" "unknown [system_one] key \"absorb_gate\"";
  system_one_rejects ~what:"a sub-table where a switch is expected"
    "[system_one.context_review]\nenabled = true\n" "context_review must be a boolean"
;;

(* otoml's strict float getter still reads a TOML integer, so the two
   boundaries can be written as 0 and 1. *)
let test_system_one_reads_integer_confidence_floor_boundaries () =
  List.iter
    (fun (literal, expected) ->
       let tail = "[system_one]\nboard_attention_confidence_floor = " ^ literal ^ "\n" in
       match Runtime_toml.parse_string (lsp_probe_config tail) with
       | Error errors ->
         failf "floor %s must parse: %s" literal (error_messages errors)
       | Ok config ->
         check (float 0.0) ("floor " ^ literal) expected
           config.Runtime_schema.system_one.Runtime_schema.board_attention_confidence_floor)
    [ "0", 0.0; "1", 1.0 ]
;;

let test_system_one_refuses_a_confidence_floor_outside_0_to_1 () =
  system_one_rejects ~what:"a floor above 1"
    "[system_one]\nboard_attention_confidence_floor = 1.5\n" "must be a number from 0 to 1";
  system_one_rejects ~what:"a negative floor"
    "[system_one]\nboard_attention_confidence_floor = -0.1\n" "must be a number from 0 to 1";
  system_one_rejects ~what:"a floor that is not a number"
    "[system_one]\nboard_attention_confidence_floor = \"low\"\n"
    "board_attention_confidence_floor must be a float"
;;

let test_system_one_refuses_a_value_that_names_nothing () =
  system_one_rejects ~what:"the endpoint key the table no longer reads"
    "[system_one]\nendpoint = \"http://127.0.0.1:9/judge\"\n" "unknown [system_one] key \"endpoint\"";
  system_one_rejects ~what:"a blank destination endpoint"
    "[system_one]\ndestinations = [{ endpoint = \"  \", model = \"m\", api_key_env = \"K\" }]\n"
    "endpoint must be non-empty";
  system_one_rejects ~what:"a destination without its key variable"
    "[system_one]\ndestinations = [{ endpoint = \"http://127.0.0.1:9/judge\", model = \"m\" }]\n"
    "api_key_env is required";
  system_one_rejects ~what:"a key variable with whitespace"
    "[system_one]\ndestinations = [{ endpoint = \"http://127.0.0.1:9/judge\", model = \"m\", api_key_env = \"A B\" }]\n"
    "must name an environment variable without whitespace";
  system_one_rejects ~what:"a stray destination key"
    "[system_one]\ndestinations = [{ endpoint = \"http://127.0.0.1:9/judge\", model = \"m\", api_key_env = \"K\", key = \"secret\" }]\n"
    "unknown [system_one.destinations[0]] key \"key\"";
  system_one_rejects ~what:"an empty destination list"
    "[system_one]\ndestinations = []\n" "destinations must name at least one server";
  system_one_rejects ~what:"the same server and model twice"
    "[system_one]\ndestinations = [{ endpoint = \"http://127.0.0.1:9/judge\", model = \"m\", api_key_env = \"K\" }, { endpoint = \"http://127.0.0.1:9/judge\", model = \"m\", api_key_env = \"L\" }]\n"
    "is listed twice";
  system_one_rejects ~what:"destinations that is not an array"
    "[system_one]\ndestinations = \"http://127.0.0.1:9/judge\"\n" "destinations must be an array of tables";
  system_one_rejects ~what:"a keeper name with whitespace"
    "[system_one]\nexcluded_keepers = [\"a b\"]\n" "must be non-empty without whitespace";
  system_one_rejects ~what:"a blank keeper name"
    "[system_one]\nexcluded_keepers = [\"\"]\n"
    "system_one.excluded_keepers: keeper name \"\" must be non-empty without whitespace";
  system_one_rejects ~what:"a non-string keeper list"
    "[system_one]\nexcluded_keepers = [1]\n" "excluded_keepers must be an array of strings";
  system_one_rejects ~what:"a non-boolean switch" "[system_one]\nenabled = \"yes\"\n" "enabled must be a boolean"
;;

(* Even a build with example recipients cannot choose where the workspace
   sends content. Check an absent table and a partial table separately. *)
let test_system_one_inherits_policy_but_no_recipients () =
  let shipped () =
    Ok (system_one_document
          (system_one_table ^ "[system_one.routes]\ncontext_review = \"example\"\n"))
  in
  let read workspace =
    match Runtime_toml.parse_system_one ~shipped (system_one_document workspace) with
    | Error errors -> failf "a partial policy must parse: %s" (error_messages errors)
    | Ok t ->
      check bool "no inherited default or role-specific recipient" true
        (t.default_route = None && t.routes = []);
      t
  in
  ignore (read "" : Runtime_schema.system_one);
  let t = read "[system_one]\nenabled = true\ncontext_review = false\n" in
  check bool "the workspace's enabled" true t.Runtime_schema.lane_enabled;
  check bool "the workspace's context_review" false t.Runtime_schema.context_review;
  check bool "the shipped board_attention" false t.Runtime_schema.board_attention;
  check (float 0.0) "the shipped board_attention_confidence_floor" 0.45
    t.Runtime_schema.board_attention_confidence_floor;
  check (list string) "the shipped excluded_keepers"
    [ "workplace-chat-context-collector"; "other" ]
    t.Runtime_schema.excluded_keepers
;;

(* The code holds no value of its own: a key neither file writes is a load
   error, and so is a build file that cannot supply the table. *)
let test_system_one_refuses_a_key_neither_file_writes () =
  let refuses ~what ~shipped workspace expected =
    match
      Runtime_toml.parse_system_one ~shipped:(fun () -> shipped) (system_one_document workspace)
    with
    | Ok _ -> failf "%s must not parse" what
    | Error errors ->
      let messages = error_messages errors in
      if not (has_substring messages expected)
      then failf "%s: expected %S in %S" what expected messages
  in
  refuses ~what:"a table in neither file"
    ~shipped:(Ok (system_one_document "[otel]\nenabled = false\n"))
    "" "has no [system_one] table";
  refuses ~what:"a key in neither table"
    ~shipped:(Ok (system_one_document "[system_one]\nenabled = true\n"))
    "[system_one]\ncontext_review = false\n"
    "system_one.board_attention: board_attention is in neither this runtime.toml nor the one this \
     masc build carries";
  refuses ~what:"a build file that cannot be read"
    ~shipped:(Error "the file is not embedded")
    "[system_one]\nenabled = false\n"
    "cannot be read: the file is not embedded"
;;

let test_lsp_servers_absent_is_empty () =
  match Runtime_toml.parse_string (lsp_probe_config "") with
  | Error errors -> failf "no [lsp] must parse: %s" (error_messages errors)
  | Ok config -> check int "no overrides" 0 (List.length config.Runtime_schema.lsp_servers)
;;

let test_lsp_servers_refuses_a_language_nobody_knows () =
  match Runtime_toml.parse_string (lsp_probe_config "[lsp.servers]\ncobol = [\"cobol-ls\"]\n") with
  | Ok _ -> fail "a language the client does not know must be refused at load"
  | Error errors ->
    check bool "the refusal names the key" true
      (List.exists (fun (e : Runtime_toml.parse_error) -> String.equal e.path "lsp.servers.cobol") errors)
;;

let test_lsp_servers_refuses_a_value_that_starts_nothing () =
  List.iter
    (fun (label, tail) ->
      match Runtime_toml.parse_string (lsp_probe_config tail) with
      | Ok _ -> failf "%s must be refused at load" label
      | Error errors ->
        check bool (label ^ " is refused at its own path") true
          (List.exists (fun (e : Runtime_toml.parse_error) -> String.equal e.path "lsp.servers.python") errors))
    [ ("an empty array", "[lsp.servers]\npython = []\n")
    ; ("a string", "[lsp.servers]\npython = \"pylsp\"\n")
    ; ("an array with a number", "[lsp.servers]\npython = [\"pylsp\", 3]\n")
    ]
;;

let test_lsp_servers_refuses_a_stray_lsp_key () =
  match Runtime_toml.parse_string (lsp_probe_config "[lsp]\nservers = {}\ntimeout = 3\n") with
  | Ok _ -> fail "a key under [lsp] other than servers must be refused"
  | Error errors ->
    check bool "the refusal names the stray key" true
      (List.exists (fun (e : Runtime_toml.parse_error) -> String.equal e.path "lsp.timeout") errors)
;;

let test_runtime_lsp_servers_answers_the_operator_then_the_table () =
  let shipped = Filename.concat (repo_root ()) "config/runtime.toml" in
  let text =
    Masc_test_deps.with_a_model (In_channel.with_open_bin shipped In_channel.input_all)
  in
  let path = Filename.temp_file "lsp_servers_" ".toml" in
  Out_channel.with_open_bin path (fun oc ->
    Out_channel.output_string oc
      (text ^ "\n[lsp.servers]\npython = [\"pylsp\"]\n"));
  match Runtime.init_default ~config_path:path with
  | Error msg -> failf "the settings plus one override should init: %s" msg
  | Ok () ->
    let servers = Runtime.lsp_servers () in
    check (pair string (list string)) "the operator's command for python"
      ("pylsp", [ "pylsp" ])
      (servers Lsp_process_manager.Python);
    check (pair string (list string)) "the client's own table for ocaml"
      (Lsp_process_manager.command_of_language Lsp_process_manager.Ocaml)
      (servers Lsp_process_manager.Ocaml)
;;

let suites =
  [ ( "lsp servers"
    , [ test_case "reads a command per language" `Quick test_lsp_servers_reads_a_command_per_language
      ; test_case "absent is empty" `Quick test_lsp_servers_absent_is_empty
      ; test_case "refuses a language nobody knows" `Quick
            test_lsp_servers_refuses_a_language_nobody_knows
      ; test_case "refuses a value that starts nothing" `Quick
            test_lsp_servers_refuses_a_value_that_starts_nothing
      ; test_case "refuses a stray [lsp] key" `Quick test_lsp_servers_refuses_a_stray_lsp_key
      ; test_case "Runtime.lsp_servers answers the operator, then the table" `Quick
            test_runtime_lsp_servers_answers_the_operator_then_the_table
      ] )
  ; ( "system_one"
    , [ test_case "absent is this build's table" `Quick
            test_system_one_absent_is_the_shipped_table
      ; test_case "inherits only policy from this build" `Quick
            test_system_one_inherits_policy_but_no_recipients
      ; test_case "refuses a key neither file writes" `Quick
            test_system_one_refuses_a_key_neither_file_writes
      ; test_case "reads the whole table" `Quick test_system_one_reads_the_whole_table
      ; test_case "reads destinations written as table headers" `Quick
            test_system_one_reads_destinations_written_as_table_headers
      ; test_case "refuses invalid routes at their TOML path" `Quick test_system_one_refuses_invalid_routes
      ; test_case "restart checks the model reader before replacing" `Quick
            test_restart_checks_the_model_reader_before_replacing
      ; test_case "reports independent table, destination and route errors" `Quick
            test_system_one_reports_independent_errors
      ; test_case "refuses a stray key" `Quick test_system_one_refuses_a_stray_key
      ; test_case "reads integer confidence floor boundaries" `Quick
            test_system_one_reads_integer_confidence_floor_boundaries
      ; test_case "refuses a confidence floor outside 0 to 1" `Quick
            test_system_one_refuses_a_confidence_floor_outside_0_to_1
      ; test_case "refuses a value that names nothing" `Quick
            test_system_one_refuses_a_value_that_names_nothing
      ] )
  ]
