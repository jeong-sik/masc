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

(* [typesafeai] is the lane's table; the key is not in it. A key the table
   leaves out, or the whole table, is read from the runtime.toml this build
   carries; a key written is read strictly, so a misspelt key is a load
   error. *)
let typesafeai_table =
  "[typesafeai]\nenabled = false\n\
   destinations = [\n\
   \  { endpoint = \"http://127.0.0.1:9/judge\", model = \"jev-1.13\", api_key_env = \"TYPESAFEAI_API_KEY\" },\n\
   \  { endpoint = \"http://127.0.0.1:9/reserve\", model = \"~typesafe/jev-latest\", api_key_env = \"OPENROUTER_API_KEY\" },\n\
   ]\n\
   board_attention = false\nboard_attention_confidence_floor = 0.45\n\
   context_review = true\nskill_applicability = true\nworkspace_memory_selection_enabled = true\n\
   excluded_keepers = [\"workplace-chat-context-collector\", \"other\"]\n"
;;

let typesafeai_document text =
  match Otoml.Parser.from_string_result text with
  | Ok document -> document
  | Error detail -> failf "the fixture must parse: %s" detail
;;

(* Two ways into the same values: a runtime.toml without the table, and the
   build file's own table read as a present one. The second also proves that
   table writes every key, since it may read no other file. *)
let test_typesafeai_absent_is_the_shipped_table () =
  let shipped_document =
    match Shipped_runtime_toml.document () with
    | Ok document -> document
    | Error detail -> failf "this build's runtime.toml must parse: %s" detail
  in
  match
    ( Runtime_toml.parse_string (lsp_probe_config "")
    , Runtime_toml.parse_typesafeai
        ~shipped:(fun () -> Error "a table that writes every key reads no other file")
        shipped_document )
  with
  | Error errors, (Ok _ | Error _) -> failf "no [typesafeai] must parse: %s" (error_messages errors)
  | Ok _, Error errors ->
    failf "this build's [typesafeai] must write every key: %s" (error_messages errors)
  | Ok config, Ok shipped ->
    check bool "the values of this build's [typesafeai]" true
      (Runtime_schema.equal_typesafeai shipped config.Runtime_schema.typesafeai)
;;

let test_typesafeai_reads_the_whole_table () =
  match Runtime_toml.parse_string (lsp_probe_config typesafeai_table) with
  | Error errors -> failf "the table must parse: %s" (error_messages errors)
  | Ok config ->
    let t = config.Runtime_schema.typesafeai in
    check bool "enabled" false t.Runtime_schema.lane_enabled;
    let first, rest = t.Runtime_schema.destinations in
    check string "first endpoint" "http://127.0.0.1:9/judge" first.Runtime_schema.endpoint;
    check string "first model" "jev-1.13" first.Runtime_schema.model;
    check string "first key variable" "TYPESAFEAI_API_KEY" first.Runtime_schema.api_key_env;
    (match rest with
     | [ second ] ->
       check string "second endpoint" "http://127.0.0.1:9/reserve" second.Runtime_schema.endpoint;
       check string "second model" "~typesafe/jev-latest" second.Runtime_schema.model;
       check string "second key variable" "OPENROUTER_API_KEY" second.Runtime_schema.api_key_env
     | _ -> failf "two destinations, in order; got %d after the first" (List.length rest));
    check bool "board_attention" false t.Runtime_schema.board_attention;
    check (float 0.0) "board_attention_confidence_floor" 0.45
      t.Runtime_schema.board_attention_confidence_floor;
    check bool "Context review enabled" true t.Runtime_schema.context_review;
    check bool "Skill applicability enabled" true t.Runtime_schema.skill_applicability;
    check bool "Shared memory selection enabled" true t.Runtime_schema.workspace_memory_selection_enabled;
    check (list string) "excluded keepers, in order"
      [ "workplace-chat-context-collector"; "other" ]
      t.Runtime_schema.excluded_keepers
;;

let test_typesafeai_reads_destinations_written_as_table_headers () =
  let tail =
    "[[typesafeai.destinations]]\nendpoint = \"http://127.0.0.1:9/judge\"\nmodel = \"jev-1.13\"\n\
     api_key_env = \"TYPESAFEAI_API_KEY\"\n\
     [[typesafeai.destinations]]\nendpoint = \"http://127.0.0.1:9/reserve\"\n\
     model = \"~typesafe/jev-latest\"\napi_key_env = \"OPENROUTER_API_KEY\"\n"
  in
  match Runtime_toml.parse_string (lsp_probe_config tail) with
  | Error errors -> failf "table headers must parse: %s" (error_messages errors)
  | Ok config ->
    let first, rest = config.Runtime_schema.typesafeai.Runtime_schema.destinations in
    check string "first endpoint" "http://127.0.0.1:9/judge" first.Runtime_schema.endpoint;
    check (list string) "the rest, in order" [ "http://127.0.0.1:9/reserve" ]
      (List.map (fun (d : Runtime_schema.typesafeai_destination) -> d.endpoint) rest)
;;

let has_substring haystack needle =
  let n = String.length needle and h = String.length haystack in
  let rec go i = i + n <= h && (String.sub haystack i n = needle || go (i + 1)) in
  n = 0 || go 0
;;

let typesafeai_rejects ~what tail expected =
  match Runtime_toml.parse_string (lsp_probe_config tail) with
  | Ok _ -> failf "%s must not parse" what
  | Error errors ->
    let messages = error_messages errors in
    if not (has_substring messages expected)
    then failf "%s: expected %S in %S" what expected messages
;;

let test_typesafeai_refuses_a_stray_key () =
  typesafeai_rejects ~what:"a stray [typesafeai] key"
    "[typesafeai]\nabsorb_gate = true\n" "unknown [typesafeai] key \"absorb_gate\"";
  typesafeai_rejects ~what:"a sub-table where a switch is expected"
    "[typesafeai.context_review]\nenabled = true\n" "context_review must be a boolean";
  typesafeai_rejects ~what:"nonboolean shared-memory selection opt-in"
    "[typesafeai]\nworkspace_memory_selection_enabled = \"true\"\n"
    "workspace_memory_selection_enabled must be a boolean"
;;

(* otoml's strict float getter still reads a TOML integer, so the two
   boundaries can be written as 0 and 1. *)
let test_typesafeai_reads_integer_confidence_floor_boundaries () =
  List.iter
    (fun (literal, expected) ->
       let tail = "[typesafeai]\nboard_attention_confidence_floor = " ^ literal ^ "\n" in
       match Runtime_toml.parse_string (lsp_probe_config tail) with
       | Error errors ->
         failf "floor %s must parse: %s" literal (error_messages errors)
       | Ok config ->
         check (float 0.0) ("floor " ^ literal) expected
           config.Runtime_schema.typesafeai.Runtime_schema.board_attention_confidence_floor)
    [ "0", 0.0; "1", 1.0 ]
;;

let test_typesafeai_refuses_a_confidence_floor_outside_0_to_1 () =
  typesafeai_rejects ~what:"a floor above 1"
    "[typesafeai]\nboard_attention_confidence_floor = 1.5\n" "must be a number from 0 to 1";
  typesafeai_rejects ~what:"a negative floor"
    "[typesafeai]\nboard_attention_confidence_floor = -0.1\n" "must be a number from 0 to 1";
  typesafeai_rejects ~what:"a floor that is not a number"
    "[typesafeai]\nboard_attention_confidence_floor = \"low\"\n"
    "board_attention_confidence_floor must be a float"
;;

let test_typesafeai_refuses_a_value_that_names_nothing () =
  typesafeai_rejects ~what:"the endpoint key the table no longer reads"
    "[typesafeai]\nendpoint = \"http://127.0.0.1:9/judge\"\n" "unknown [typesafeai] key \"endpoint\"";
  typesafeai_rejects ~what:"a blank destination endpoint"
    "[typesafeai]\ndestinations = [{ endpoint = \"  \", model = \"m\", api_key_env = \"K\" }]\n"
    "endpoint must be non-empty";
  typesafeai_rejects ~what:"a destination without its key variable"
    "[typesafeai]\ndestinations = [{ endpoint = \"http://127.0.0.1:9/judge\", model = \"m\" }]\n"
    "api_key_env is required";
  typesafeai_rejects ~what:"a key variable with whitespace"
    "[typesafeai]\ndestinations = [{ endpoint = \"http://127.0.0.1:9/judge\", model = \"m\", api_key_env = \"A B\" }]\n"
    "must name an environment variable without whitespace";
  typesafeai_rejects ~what:"a stray destination key"
    "[typesafeai]\ndestinations = [{ endpoint = \"http://127.0.0.1:9/judge\", model = \"m\", api_key_env = \"K\", key = \"secret\" }]\n"
    "unknown [typesafeai.destinations[0]] key \"key\"";
  typesafeai_rejects ~what:"an empty destination list"
    "[typesafeai]\ndestinations = []\n" "destinations must name at least one server";
  typesafeai_rejects ~what:"the same server and model twice"
    "[typesafeai]\ndestinations = [{ endpoint = \"http://127.0.0.1:9/judge\", model = \"m\", api_key_env = \"K\" }, { endpoint = \"http://127.0.0.1:9/judge\", model = \"m\", api_key_env = \"L\" }]\n"
    "is listed twice";
  typesafeai_rejects ~what:"destinations that is not an array"
    "[typesafeai]\ndestinations = \"http://127.0.0.1:9/judge\"\n" "destinations must be an array of tables";
  typesafeai_rejects ~what:"a keeper name with whitespace"
    "[typesafeai]\nexcluded_keepers = [\"a b\"]\n" "must be non-empty without whitespace";
  typesafeai_rejects ~what:"a blank keeper name"
    "[typesafeai]\nexcluded_keepers = [\"\"]\n"
    "typesafeai.excluded_keepers: keeper name \"\" must be non-empty without whitespace";
  typesafeai_rejects ~what:"a non-string keeper list"
    "[typesafeai]\nexcluded_keepers = [1]\n" "excluded_keepers must be an array of strings";
  typesafeai_rejects ~what:"a non-boolean switch" "[typesafeai]\nenabled = \"yes\"\n" "enabled must be a boolean"
;;

(* A workspace table names what it changes. Each key it leaves out comes from
   the build's table, here [typesafeai_table], whose every value differs from
   the workspace's. *)
let test_typesafeai_reads_a_left_out_key_from_the_shipped_table () =
  match
    Runtime_toml.parse_typesafeai
      ~shipped:(fun () -> Ok (typesafeai_document typesafeai_table))
      (typesafeai_document "[typesafeai]\nenabled = true\ncontext_review = false\n")
  with
  | Error errors -> failf "a table that leaves keys out must parse: %s" (error_messages errors)
  | Ok t ->
    check bool "the workspace's enabled" true t.Runtime_schema.lane_enabled;
    check bool "the workspace's context_review" false t.Runtime_schema.context_review;
    let first, rest = t.Runtime_schema.destinations in
    check (list string) "the shipped destinations, in order"
      [ "http://127.0.0.1:9/judge"; "http://127.0.0.1:9/reserve" ]
      (List.map (fun (d : Runtime_schema.typesafeai_destination) -> d.endpoint) (first :: rest));
    check bool "the shipped board_attention" false t.Runtime_schema.board_attention;
    check (float 0.0) "the shipped board_attention_confidence_floor" 0.45
      t.Runtime_schema.board_attention_confidence_floor;
    check (list string) "the shipped excluded_keepers"
      [ "workplace-chat-context-collector"; "other" ]
      t.Runtime_schema.excluded_keepers
;;

(* The code holds no value of its own: a key neither file writes is a load
   error, and so is a build file that cannot supply the table. *)
let test_typesafeai_refuses_a_key_neither_file_writes () =
  let refuses ~what ~shipped workspace expected =
    match
      Runtime_toml.parse_typesafeai ~shipped:(fun () -> shipped) (typesafeai_document workspace)
    with
    | Ok _ -> failf "%s must not parse" what
    | Error errors ->
      let messages = error_messages errors in
      if not (has_substring messages expected)
      then failf "%s: expected %S in %S" what expected messages
  in
  refuses ~what:"a table in neither file"
    ~shipped:(Ok (typesafeai_document "[otel]\nenabled = false\n"))
    "" "has no [typesafeai] table";
  refuses ~what:"a key in neither table"
    ~shipped:(Ok (typesafeai_document "[typesafeai]\nenabled = true\n"))
    "[typesafeai]\ncontext_review = false\n"
    "typesafeai.destinations: destinations is in neither this runtime.toml nor the one this \
     masc build carries";
  refuses ~what:"a build file that cannot be read"
    ~shipped:(Error "the file is not embedded")
    "[typesafeai]\nenabled = false\n"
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
  ; ( "typesafeai"
    , [ test_case "absent is this build's table" `Quick
            test_typesafeai_absent_is_the_shipped_table
      ; test_case "reads a left-out key from this build's table" `Quick
            test_typesafeai_reads_a_left_out_key_from_the_shipped_table
      ; test_case "refuses a key neither file writes" `Quick
            test_typesafeai_refuses_a_key_neither_file_writes
      ; test_case "reads the whole table" `Quick test_typesafeai_reads_the_whole_table
      ; test_case "reads destinations written as table headers" `Quick
            test_typesafeai_reads_destinations_written_as_table_headers
      ; test_case "refuses a stray key" `Quick test_typesafeai_refuses_a_stray_key
      ; test_case "reads integer confidence floor boundaries" `Quick
            test_typesafeai_reads_integer_confidence_floor_boundaries
      ; test_case "refuses a confidence floor outside 0 to 1" `Quick
            test_typesafeai_refuses_a_confidence_floor_outside_0_to_1
      ; test_case "refuses a value that names nothing" `Quick
            test_typesafeai_refuses_a_value_that_names_nothing
      ] )
  ]
