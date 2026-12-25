open Alcotest
open Test_runtime_config_validity_fixture

module Exact_output = Agent_core.Exact_output

(* An account of each kind, and the models the steps of a job name. *)
let job_accounts =
  {|[providers.own]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
exact-body-timeout-s = 120.0

[providers.client]
protocol = "claude-code"
command = "claude"
max-concurrent = 1

[runtime.services.own.models.small]
max-context = 8192
tools-support = false

[runtime.services.own.models.large]
max-context = 8192
tools-support = false

|}
;;

let small_step = {|{ service = "own", model = "small" }|}

let large_step = {|{ service = "own", model = "large" }|}

let client_step = {|{ service = "claude-code", model = "opus" }|}

let steps_line steps = Printf.sprintf "steps = [%s]\n" (String.concat ", " steps)

let test_exact_lane_activity_preserves_configuration () =
  let parse lane body = Runtime_toml.parse_string
    (job_accounts ^ "[runtime.exact_output_lanes." ^ lane ^ "]\n" ^ body) in
  let one body = match parse "librarian_exact" body with
    | Ok config -> (match config.Runtime_schema.exact_output_lane_decls with
      | [lane] -> lane | _ -> fail "expected one lane")
    | Error _ -> fail "lane activity did not parse" in
  let configured = steps_line [ large_step; client_step; small_step ] ^ "max_output_tokens=123\n" in
  let original = one configured in
  check bool "omission accepts existing configuration" true original.enabled;
  let off = one ("enabled=false\n" ^ configured) in
  check bool "disable changes only activity" true
    (Runtime_schema.equal_exact_output_lane_decl {original with enabled=false} off);
  check bool "off can be configured before selecting candidates" false (one "enabled=false\n").enabled;
  List.iter (fun (lane,body) -> match parse lane body with
    | Error _ -> () | Ok _ -> fail "invalid activity accepted")
    ["librarian_exact", "enabled=\"false\"\n" ^ steps_line [ small_step ];
     "board_attention_exact", "enabled=false\n" ^ steps_line [ small_step ];
     "hitl_auto_judge", "enabled=false\n" ^ steps_line [ small_step ]]
;;

let test_exact_output_lane_rejects_unknown_key () =
  let config =
    job_accounts
    ^ "[runtime.exact_output_lanes.librarian_exact]\n"
    ^ steps_line [ small_step ]
    ^ "max_output_token = 4096\n"
  in
  match Runtime_toml.parse_string config with
  | Error errors ->
    check bool "unknown exact-output lane key is named" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String.equal
              error.path
              "runtime.exact_output_lanes.librarian_exact.max_output_token")
         errors)
  | Ok _ -> fail "unknown exact-output lane key must fail config parsing"

(* The standalone-lane projection draws one row per [Standalone_lane.t], so a
   table under any other name published and then showed nowhere. *)
let test_exact_output_lane_rejects_unknown_lane_id () =
  let config =
    job_accounts ^ "[runtime.exact_output_lanes.librarain_exact]\n" ^ steps_line [ small_step ]
  in
  match Runtime_toml.parse_string config with
  | Error errors ->
    check bool "unknown exact-output lane id is named" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String.equal
              error.path
              "runtime.exact_output_lanes.librarain_exact")
         errors)
  | Ok _ -> fail "unknown exact-output lane id must fail config parsing"

(* RFC operator-quiz §4.3 K1: an add-on lane table takes a built-in lane
   table's keys and rules, loads into the same list, and is never required.
   Before this table had a parser it fell into the [runtime.<profile>] branch
   and was ignored without a word. *)
let test_addon_exact_output_lanes_load_with_builtin_rules () =
  let config =
    job_accounts
    ^ "[runtime.exact_output_lanes.librarian_exact]\n"
    ^ steps_line [ small_step ]
    ^ "[runtime.addon_exact_lanes.operator-quiz.author]\n"
    ^ steps_line [ small_step; client_step ]
    ^ "max_output_tokens = 8192\n"
    ^ "[runtime.addon_exact_lanes.operator-quiz.grade]\nenabled = false\n"
    ^ steps_line [ large_step ]
    ^ "[runtime.addon_exact_lanes.\"team.quiz\".author]\n"
    ^ steps_line [ small_step ]
  in
  match Runtime_toml.parse_string config with
  | Error errors ->
    failf "add-on lane tables must load: %s"
      (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors))
  | Ok config ->
    let lanes = config.Runtime_schema.exact_output_lane_decls in
    let key (lane : Runtime_schema.exact_output_lane_decl) = Runtime_schema.exact_lane_key lane.owner in
    check (list string) "built-in and add-on lanes load into one list"
      [ "librarian_exact"; "operator-quiz/author"; "operator-quiz/grade"; "team.quiz/author" ]
      (List.map key lanes);
    List.iter (fun (lane : Runtime_schema.exact_output_lane_decl) ->
        check bool (key lane ^ " reads back to its owner") true
          (Runtime_schema.exact_lane_owner_of_key (key lane) = Some lane.owner))
      lanes;
    let find wanted = List.find (fun lane -> key lane = wanted) lanes in
    check (list string) "an add-on lane keeps its steps in order" [ "own.small"; "client.opus" ]
      (find "operator-quiz/author").slot_ids;
    check (option int) "and its output budget" (Some 8192) (find "operator-quiz/author").max_output_tokens;
    check bool "an add-on lane may be off: none is required" false (find "operator-quiz/grade").enabled;
    check string "a declaration id that is not a bare key is quoted in the table name"
      "runtime.addon_exact_lanes.\"team.quiz\".author"
      (Runtime_schema.exact_lane_table_name (find "team.quiz/author").owner);
    (* The key splits at its last slash, so an output may never hold one. *)
    List.iter (fun (label, declaration_id, output) ->
        check bool (label ^ " cannot be an add-on lane") true
          (Result.is_error (Runtime_schema.addon_lane ~declaration_id ~output)))
      [ "an output with a slash", "a", "b/c"; "a blank declaration id", " ", "author";
        "an upper-case output", "quiz", "Author" ]

let test_curator_models_belong_to_the_actual_installation () =
  let retired =
    job_accounts
    ^ "[runtime.exact_output_lanes.workspace_curator_exact]\n"
    ^ steps_line [ small_step ]
  in
  (match Runtime_toml.parse_string retired with
   | Ok _ -> fail "a retained observation cannot configure a builtin model route"
   | Error errors ->
     check bool "the refused table is identified" true
       (List.exists (fun (error : Runtime_toml.parse_error) ->
          String.equal error.path "runtime.exact_output_lanes.workspace_curator_exact") errors));
  let source =
    job_accounts
    ^ "[runtime.addon_exact_lanes.\"custom.curator\".classification]\n"
    ^ steps_line [ small_step; client_step ]
    ^ "[runtime.addon_exact_lanes.\"custom.curator\".briefing]\n"
    ^ steps_line [ large_step; client_step ]
  in
  match Runtime_toml.parse_string source with
  | Error _ -> fail "actual installation output routes must parse"
  | Ok config ->
    let lanes = config.Runtime_schema.exact_output_lane_decls in
    check int "two independent output routes" 2 (List.length lanes);
    List.iter (fun (output,http,cli) ->
      let lane = List.find (fun (lane : Runtime_schema.exact_output_lane_decl) ->
        String.equal (Runtime_schema.exact_lane_key lane.owner) ("custom.curator/" ^ output)) lanes in
      check (list string) "output candidates of both kinds" [http; cli] lane.slot_ids;
      match lane.owner with
      | Runtime_schema.Addon owner ->
        check string "actual installation identity" "custom.curator" owner.declaration_id;
        check string "declared output identity" output owner.output
      | Runtime_schema.Builtin _ -> fail "an Addon output became a builtin route")
      ["classification","own.small","client.opus"; "briefing","own.large","client.opus"]

let test_addon_exact_output_lane_tables_are_refused_where_wrong () =
  List.iter (fun (label, config, path) ->
      match Runtime_toml.parse_string (job_accounts ^ config) with
      | Ok _ -> failf "%s loaded" label
      | Error errors ->
        check bool (label ^ " is named at its table") true
          (List.exists (fun (error : Runtime_toml.parse_error) -> String.equal error.path path) errors))
    [ ( "an unknown key"
      , "[runtime.addon_exact_lanes.quiz.author]\n" ^ steps_line [ small_step ] ^ "max_output_token = 1\n"
      , "runtime.addon_exact_lanes.quiz.author.max_output_token" )
    ; ( "an output name that is not one"
      , "[runtime.addon_exact_lanes.quiz.Author]\n" ^ steps_line [ small_step ]
      , "runtime.addon_exact_lanes.quiz.Author" )
    ; ( "a list of steps with none in it"
      , "[runtime.addon_exact_lanes.quiz.author]\n" ^ steps_line []
      , "runtime.addon_exact_lanes.quiz.author.steps" )
    ; ( "a declaration with no output"
      , "[runtime.addon_exact_lanes.quiz]\n"
      , "runtime.addon_exact_lanes.quiz" )
    ; ( "an output that is not a table"
      , "[runtime.addon_exact_lanes.quiz]\nauthor = \"own.small\"\n"
      , "runtime.addon_exact_lanes.quiz.author" )
    ; ( "a scalar in place of the tables"
      , "[runtime]\naddon_exact_lanes = 1\n"
      , "runtime.addon_exact_lanes" ) ]

(* Startup requires a model for every id in Standalone_lane.required_ids, of
   the job's own or of the default order. #25671 added hitl_auto_judge and main
   failed every push for ~29 hours, because the boot path that would have caught
   it runs only on push-to-main (#25663). This reads the value startup reads. *)
let render_runtime_toml_errors (errors : Runtime_toml.parse_error list) =
  errors
  |> List.map (fun (error : Runtime_toml.parse_error) ->
    Printf.sprintf "%s: %s" error.path error.message)
  |> String.concat "; "
;;

let assert_mandatory_exact_output_lanes_declared ~label path =
  check bool (label ^ " exists") true (Sys.file_exists path);
  match Runtime_toml.parse_file path with
  | Error errors -> failf "%s should load: %s" label (render_runtime_toml_errors errors)
  | Ok (config : Runtime_schema.config) ->
    List.iter
      (fun lane_id ->
         match
           List.find_opt
             (fun (lane : Runtime_schema.exact_output_lane_decl) ->
                String.equal (Runtime_schema.exact_lane_key lane.owner) lane_id)
             config.exact_output_lane_decls
         with
         | None ->
           failf
             "%s must declare mandatory exact-output lane %s; startup raises \
              Config_error instead of synthesizing it"
             label
             lane_id
         | Some { slot_ids = []; _ } ->
           failf
             "%s declares mandatory exact-output lane %s with no slots; startup \
              requires at least one AGENT_CORE target ref"
             label
             lane_id
         | Some { slot_ids = _ :: _; _ } -> ())
      Standalone_lane.required_ids
;;

let boot_path_fixtures_root () =
  Filename.concat (repo_root ()) "scripts/fixtures"
;;

let release_evidence_fixture_dir () =
  Filename.concat (boot_path_fixtures_root ()) "release-evidence"
;;

(* Discovered, not enumerated: any scripts/fixtures/<name>/runtime.toml is a
   boot-path config and is checked without touching this test. Enumerating the
   sites by hand is what let four of them be patched in #25700 while the fifth
   drifted. *)
let discover_boot_path_fixture_runtime_tomls () =
  let root = boot_path_fixtures_root () in
  if not (Sys.file_exists root) then []
  else
    Sys.readdir root
    |> Array.to_list
    |> List.sort String.compare
    |> List.filter_map (fun entry ->
      let candidate = Filename.concat (Filename.concat root entry) "runtime.toml" in
      if Sys.file_exists candidate then Some ("scripts/fixtures/" ^ entry ^ "/runtime.toml", candidate)
      else None)
;;

let test_repo_runtime_toml_declares_mandatory_exact_output_lanes () =
  assert_mandatory_exact_output_lanes_declared
    ~label:"config/runtime.toml"
    (Filename.concat (repo_root ()) "config/runtime.toml")
;;

let test_boot_path_fixtures_declare_mandatory_exact_output_lanes () =
  let fixtures = discover_boot_path_fixture_runtime_tomls () in
  (* Without this the scan below passes vacuously when discovery finds nothing —
     the same absence-is-invisible shape this whole test exists to reject. *)
  check bool "at least one boot-path fixture was discovered" true (fixtures <> []);
  List.iter
    (fun (label, path) -> assert_mandatory_exact_output_lanes_declared ~label path)
    fixtures
;;

(* #25685: a boot that finds several mandatory lanes unusable reports all of
   them in one Config_error, so the first failed boot names every key to set,
   and the error points at the keys, not at resetting runtime.toml. *)
let mandatory_lane_violation_pair = function
  | Server_runtime_bootstrap.Mandatory_lane_missing { lane_id } -> "missing", lane_id
  | Server_runtime_bootstrap.Mandatory_lane_without_slots { lane_id } ->
    "without_slots", lane_id
;;

let test_boot_reports_every_unusable_mandatory_exact_output_lane_at_once () =
  let lane_ids = Standalone_lane.required_ids in
  let violations lanes =
    Server_runtime_bootstrap.For_testing.mandatory_exact_output_lane_violations lanes
    |> List.map mandatory_lane_violation_pair
  in
  let lane_decl ?(slot_ids = []) id =
    { Runtime_schema.owner = Option.get (Runtime_schema.exact_lane_owner_of_key id)
    ; enabled = true; steps = Own []; slot_ids; max_output_tokens = None }
  in
  match lane_ids with
  | [] | [ _ ] -> fail "this case needs at least two mandatory lanes"
  | first :: rest ->
    check
      (list (pair string string))
      "no declarations: every mandatory lane is missing"
      (List.map (fun lane_id -> "missing", lane_id) lane_ids)
      (violations []);
    let declared = [ lane_decl first ] in
    check
      (list (pair string string))
      "one empty, the rest undeclared: all reported"
      (("without_slots", first) :: List.map (fun lane_id -> "missing", lane_id) rest)
      (violations declared);
    check
      (list (pair string string))
      "every lane with a slot of either kind: nothing reported"
      []
      (violations
         (lane_decl ~slot_ids:[ "cli.runtime" ] first
          :: List.map (fun lane_id -> lane_decl ~slot_ids:[ "provider.model" ] lane_id) rest));
    (match
       Server_runtime_bootstrap.For_testing.require_explicit_mandatory_exact_output_lanes declared
     with
     | () -> fail "unusable mandatory lanes must raise Config_error"
     | exception Env_config_core.Config_error message ->
       List.iter
         (fun lane_id ->
            check bool
              (Printf.sprintf "the one error names the key for %s" lane_id)
              true
              (String_util.contains_substring
                 message
                 ("runtime.exact_output_lanes." ^ lane_id)))
         lane_ids;
       check bool "the error does not advise reseeding" false
         (String_util.contains_substring message "reseed"))
;;

(* Every shipped config -- the seed and each boot-path fixture -- is read by a
   real boot, so an exact slot on an HTTP provider without
   [exact-body-timeout-s] would refuse the whole file there (#38779). Read at
   parse level on purpose: a full load of the seed needs a deployment catalog
   and credentials this test does not own, and would hide this finding behind
   whichever unrelated check fails first. *)
let exact_slots_missing_body_deadline (config : Runtime_schema.config) =
  let provider_of_slot slot_id =
    match
      List.find_opt
        (fun binding -> String.equal (Runtime_instance.id_of_binding binding) slot_id)
        config.bindings
    with
    | None -> None
    | Some (binding : Runtime_schema.binding) ->
      List.find_opt
        (fun (provider : Runtime_schema.provider) ->
           String.equal provider.id binding.provider_id)
        config.providers
  in
  List.concat_map
    (fun (lane : Runtime_schema.exact_output_lane_decl) ->
       List.filter_map
         (fun slot_id ->
            match provider_of_slot slot_id with
            | None -> None
            | Some { Runtime_schema.transport = Runtime_schema.Cli _; _ } -> None
            | Some { Runtime_schema.transport = Runtime_schema.Http _; exact_body_timeout_s = Some _; _ } ->
              None
            | Some { Runtime_schema.transport = Runtime_schema.Http _; exact_body_timeout_s = None; id; _ } ->
              Some (Printf.sprintf "%s slot %s (provider %s)" (Runtime_schema.exact_lane_key lane.owner) slot_id id))
         lane.slot_ids)
    config.exact_output_lane_decls
;;

let test_shipped_configs_declare_exact_slot_body_deadlines () =
  let shipped =
    ("config/runtime.toml", Filename.concat (repo_root ()) "config/runtime.toml")
    :: discover_boot_path_fixture_runtime_tomls ()
  in
  List.iter
    (fun (label, path) ->
       match Runtime_toml.parse_file path with
       | Error errors -> failf "%s should parse: %s" label (render_runtime_toml_errors errors)
       | Ok config ->
         check (list string)
           (label ^ " exact slots whose HTTP provider declares no exact-body-timeout-s")
           []
           (exact_slots_missing_body_deadline config))
    shipped
;;

(* release-evidence.sh boots the installed binary with no environment secret,
   so the second startup gate (require_usable_mandatory_exact_output_lanes,
   which calls resolve_lane) only passes if the fixture's lane slots are
   admitted and resolved from the fixture's synthetic inline credential. The
   assertions below require the provider to own that inline credential. *)
let test_release_evidence_fixture_lanes_resolve_without_environment_credentials () =
  let fixture_dir = release_evidence_fixture_dir () in

  let fixture_runtime_path = Filename.concat fixture_dir "runtime.toml" in
  match Runtime_toml.parse_file fixture_runtime_path with
  | Error errors ->
    failf
      "release-evidence smoke runtime.toml should load: %s"
      (render_runtime_toml_errors errors)
  | Ok (config : Runtime_schema.config) ->
    let provider =
      match
        List.find_opt
          (fun (provider : Runtime_schema.provider) ->
             String.equal provider.id "ollama_cloud")
          config.providers
      with
      | Some provider -> provider
      | None -> fail "release-evidence smoke must declare its loopback provider"
    in
    (match provider.transport with
     | Runtime_schema.Http endpoint ->
       check string "release-evidence provider stays isolated" "http://127.0.0.1:9/v1" endpoint
     | Runtime_schema.Cli _ -> fail "release-evidence provider must use the loopback HTTP fixture");
    (match provider.credentials with
     | Some (Runtime_schema.Inline "release-evidence-loopback") -> ()
     | _ -> fail "release-evidence provider must own its synthetic inline credential");
    let snapshot = snapshot_of_config ~label:"release-evidence smoke" fixture_runtime_path in
    let default_runtime_id =
      match config.orders.declared with
      | [ { id; steps = [ { calls = [ { runtime_id; _ } ]; _ } ]; _ } ]
        when config.default_runtime_id = Some id -> runtime_id
      | _ -> fail "release-evidence smoke must declare one order of one step, its default"
    in
    let binding =
      match
        List.find_opt
          (fun (binding : Runtime_schema.binding) ->
             String.equal
               (Runtime_schema.binding_key binding)
               default_runtime_id)
          config.bindings
      with
      | Some binding -> binding
      | None ->
        failf
          "release-evidence smoke default runtime %s must resolve to a binding"
          default_runtime_id
    in
    let runtime =
      match Runtime_instance.of_binding config binding with
      | Ok runtime -> runtime
      | Error reason ->
        failf
          "release-evidence smoke default runtime must materialize: %s"
          (Runtime_config_error.string_of_drop_reason reason)
    in
    let provider_config = agent_core_provider_config runtime in
    check bool "synthetic credential reaches dispatch" false
      (Llm_provider.Secret.is_empty provider_config.api_key);
    (match Runtime_instance.validate_dispatch_credential ~provider_config runtime with
     | Ok () -> ()
     | Error error ->
       failf
         "release-evidence smoke dispatch credential must be usable: %s"
         (Runtime_instance.dispatch_credential_error_to_string error));
    List.iter
      (fun lane_id ->
         match
           List.find_opt
             (fun (lane : Runtime_schema.exact_output_lane_decl) ->
                String.equal (Runtime_schema.exact_lane_key lane.owner) lane_id)
             config.exact_output_lane_decls
         with
         | None ->
           failf
             "release-evidence smoke runtime.toml must declare lane %s"
             lane_id
         | Some lane ->
           check bool
             (Printf.sprintf "lane %s has slots" lane_id)
             true
             (lane.slot_ids <> []);
           List.iter
             (fun target_ref ->
                match Exact_output.admit_target_ref snapshot target_ref with
                | Error _ ->
                  failf
                    "release-evidence smoke lane %s target %s must exist in the \
                     frozen catalog"
                    lane_id
                    target_ref
                | Ok admitted_target ->
                  (match Exact_output.resolve_target admitted_target with
                   | Ok _ -> ()
                   | Error _ ->
                     failf
                       "release-evidence smoke lane %s target %s must resolve \
                        with no credential in the environment"
                       lane_id
                       target_ref))
             lane.slot_ids)
      Standalone_lane.required_ids
;;

(* A job without steps follows the default order. Where the default names none,
   that is what the file is refused for, and not the job. *)
let test_a_job_that_follows_no_order_leaves_the_refusal_to_the_default () =
  let refusal text =
    with_temp_runtime_toml text @@ fun path ->
    match Runtime_config_load.load_list ~config_path:path with
    | Error refusal -> refusal
    | Ok _ -> failf "loaded:\n%s" text
  in
  List.iter
    (fun job ->
       (match refusal (job_accounts ^ job) with
        | Runtime_config_error.Default_runtime_absent -> ()
        | _ -> failf "without a default, another refusal than for the default: %s" job);
       match refusal ("[runtime]\ndefault = \"gone\"\n" ^ job_accounts ^ job) with
       | Runtime_config_error.Order_not_declared _ -> ()
       | _ -> failf "with a default that is no order, another refusal than for the default: %s" job)
    [ "[runtime.exact_output_lanes.librarian_exact]\nenabled = true\n"
    ; "[runtime.addon_exact_lanes.quiz.author]\n"
    ]
;;

(* (#38779) An exact slot on an HTTP
   provider without [exact-body-timeout-s] used to load as valid and then be
   refused on every request, falling to the next slot with one WARN per request
   that named neither the key nor where it goes. The provider below declares
   [connect-timeout-s] on purpose: that deadline ends at the response headers
   and must not be read as enough. *)
let exact_deadline_body_timeout_s = 120.0

let exact_deadline_runtime_toml ~body_timeout ~lane =
  Printf.sprintf
    "[providers.openai-responses]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1\"\n\
     credentials = { type = \"inline\", value = \"synthetic-no-network\" }\n\
     connect-timeout-s = 30.0\n\
     %s\n\
     [providers.subscription]\n\
     protocol = \"claude-code\"\n\
     command = \"/usr/bin/true\"\n\
     max-concurrent = 2\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"openai-responses\", model = \"gpt-5.6-luna\" }]\n\
     \n\
     [runtime.services.claude-code.models.seeded]\n\
     max-context = 200000\n\
     \n\
     %s"
    (match body_timeout with
     | None -> ""
     | Some seconds ->
       Printf.sprintf "%s = %.1f\n" Runtime_schema.exact_body_timeout_s_key seconds)
    lane
;;

let http_lane lane_id =
  Printf.sprintf
    "[runtime.exact_output_lanes.%s]\n\
     steps = [{ service = \"openai-responses\", model = \"gpt-5.6-luna\" }]\n"
    lane_id
;;

let http_slot_lane = http_lane "librarian_exact"

(* Two lanes on the same deadline-less provider, so a report that stops at
   the first slot shows up as one entry where two are owed. *)
let two_http_slot_lanes = http_slot_lane ^ "\n" ^ http_lane "hitl_auto_judge"

(* Load the file the way boot does and hand back the degraded record it left,
   with the runtime state restored afterwards. *)
let gaps_after_boot_load content =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot) @@ fun () ->
  with_temp_runtime_toml content (fun path ->
    (match Runtime.init_default ~config_path:path with
     | Ok () -> ()
     | Error detail -> failf "boot must not refuse the file for rule 3: %s" detail);
    ( Runtime.exact_slot_body_deadline_gaps ()
    , Runtime.startup_report_to_yojson () ))
;;

let gap_triples gaps =
  List.map
    (fun (gap : Runtime_config_error.exact_slot_body_deadline_gap) ->
       Printf.sprintf "%s/%s/%s" (Runtime_schema.exact_lane_key gap.owner) gap.slot_id gap.provider_id)
    gaps
;;

(* Boot does not stop for rule 3 (owner decision, #38779): the file loads,
   and every offending slot is kept as a degraded record the startup report
   names, with the key to add. *)
let test_exact_slot_without_body_deadline_loads_degraded () =
  let gaps, report =
    gaps_after_boot_load
      (exact_deadline_runtime_toml ~body_timeout:None ~lane:two_http_slot_lanes)
  in
  check (list string) "every offending lane, slot and provider is recorded"
    [ "librarian_exact/openai-responses.gpt-5.6-luna/openai-responses"
    ; "hitl_auto_judge/openai-responses.gpt-5.6-luna/openai-responses"
    ]
    (gap_triples gaps);
  let open Yojson.Safe.Util in
  check string "the startup report is degraded" "degraded"
    (report |> member "status" |> to_string);
  check string "and says why" "exact_slot_body_deadline_absent"
    (report |> member "terminal_reason" |> to_string);
  check int "and lists each slot" 2
    (report |> member "exact_slot_body_deadline_gaps" |> to_list |> List.length);
  check bool "the message names the key to add" true
    (String_util.contains_substring
       (report |> member "message" |> to_string)
       Runtime_schema.exact_body_timeout_s_key)
;;

let test_exact_slot_with_body_deadline_loads () =
  let gaps, report =
    gaps_after_boot_load
      (exact_deadline_runtime_toml
         ~body_timeout:(Some exact_deadline_body_timeout_s)
         ~lane:two_http_slot_lanes)
  in
  check (list string) "a declared body deadline leaves nothing out" [] (gap_triples gaps);
  check string "and the startup report stays ok" "ok"
    Yojson.Safe.Util.(report |> member "status" |> to_string)
;;

(* Official clients are not HTTP targets: the rule reads the HTTP runtimes of a
   lane only, so the same provider without the key records nothing when the lane
   walks an official client. *)
let test_exact_cli_slots_carry_no_body_deadline_rule () =
  let gaps, _report =
    gaps_after_boot_load
      (exact_deadline_runtime_toml
         ~body_timeout:None
         ~lane:
           "[runtime.exact_output_lanes.librarian_exact]\n\
            steps = [{ service = \"claude-code\", model = \"seeded\" }]\n")
  in
  check (list string) "CLI slots carry no body deadline rule" [] (gap_triples gaps)
;;

let test_saving_an_exact_slot_without_body_deadline_is_refused () =
  let baseline =
    exact_deadline_runtime_toml
      ~body_timeout:(Some exact_deadline_body_timeout_s)
      ~lane:""
  in
  let refused = exact_deadline_runtime_toml ~body_timeout:None ~lane:two_http_slot_lanes in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot) @@ fun () ->
  with_temp_runtime_toml baseline (fun path ->
    (match Runtime_config_commit.save_config_text ~runtime_config_path:path refused with
     | Ok _receipt -> fail "a save that leaves an exact slot without a body deadline must fail"
     | Error detail ->
       List.iter
         (fun lane_table ->
            check bool ("the refusal names " ^ lane_table) true
              (String_util.contains_substring detail lane_table))
         [ "[runtime.exact_output_lanes.librarian_exact]"
         ; "[runtime.exact_output_lanes.hitl_auto_judge]"
         ];
       check bool "the refusal names the missing key" true
         (String_util.contains_substring detail Runtime_schema.exact_body_timeout_s_key));
    check string "the refused save leaves the file as it was" baseline
      (Fs_compat.load_file path))
;;

let test_saving_off_lane_without_body_deadline_preserves_candidates () =
  let baseline = exact_deadline_runtime_toml
    ~body_timeout:(Some exact_deadline_body_timeout_s) ~lane:"" in
  let dormant = exact_deadline_runtime_toml ~body_timeout:None
    ~lane:(http_slot_lane ^ "enabled = false\n") in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot) @@ fun () ->
  with_temp_runtime_toml baseline (fun path ->
    (match Runtime_config_commit.save_config_text ~runtime_config_path:path dormant with
     | Ok _ -> ()
     | Error error -> failf "off HTTP lane deadline blocked save: %s" error);
    check string "save retains the exact off declaration" dormant (Fs_compat.load_file path))
;;

(* Owner rule: never a hard gate on keeper actions. A file that already
   carries a gap on disk keeps saving for unrelated edits -- a keeper
   assignment here -- because boot already keeps that gap as degraded. *)
let save_over_on_disk ~on_disk text =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot) @@ fun () ->
  with_temp_runtime_toml on_disk (fun path ->
    let result = Runtime_config_commit.save_config_text ~runtime_config_path:path text in
    result, Fs_compat.load_file path)
;;

let gap_on_disk = exact_deadline_runtime_toml ~body_timeout:None ~lane:http_slot_lane

let test_an_existing_gap_does_not_block_an_unrelated_save () =
  let assigned = gap_on_disk ^ "\n[runtime.assignments]\nkeeper_a = \"main\"\n" in
  match save_over_on_disk ~on_disk:gap_on_disk assigned with
  | Ok _receipt, written -> check string "the assignment is written" assigned written
  | Error detail, _ -> failf "a gap already on disk must not block this save: %s" detail
;;

let test_a_save_adding_a_gap_names_only_the_added_one () =
  let added = exact_deadline_runtime_toml ~body_timeout:None ~lane:two_http_slot_lanes in
  match save_over_on_disk ~on_disk:gap_on_disk added with
  | Ok _, _ -> fail "a save adding a gap must be refused"
  | Error detail, written ->
    check bool "the added lane is named" true
      (String_util.contains_substring detail "[runtime.exact_output_lanes.hitl_auto_judge]");
    check bool "the gap already on disk is not" false
      (String_util.contains_substring detail "[runtime.exact_output_lanes.librarian_exact]");
    check string "nothing is written" gap_on_disk written
;;

let test_load_allows_a_lane_that_mixes_checkpoint_owners () =
  with_fake_runtime_model_catalog @@ fun () ->
  with_temp_runtime_toml
    "[providers.local]\n\
     display-name = \"Local\"\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://localhost:11434\"\n\
     \n\
     [providers.subscription]\n\
     display-name = \"Claude Code Subscription\"\n\
     protocol = \"claude-code\"\n\
     command = \"/usr/bin/true\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"chat\" }]\n\
     \n\
     [runtime.orders.\"subscription.sonnet\"]\n\
     steps = [\n\
     \  { service = \"claude-code\", model = \"sonnet\" },\n\
     \  { service = \"local\", model = \"chat\" },\n\
     ]\n\
     \n\
     [runtime.services.local.models.chat]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.services.claude-code.models.sonnet]\n\
     max-context = 200000\n"
    (fun path ->
      match load_list_text ~config_path:path with
      | Ok _ -> ()
      | Error msg -> failf "a mixed-owner failover order must load: %s" msg)

let suites =
  [ ( "exact-output lanes"
    , [ test_case "exact lane activity preserves settings and required lanes" `Quick test_exact_lane_activity_preserves_configuration
      ; test_case "exact-output lane rejects unknown keys" `Quick
            test_exact_output_lane_rejects_unknown_key
      ; test_case "exact-output lane rejects unknown lane ids" `Quick
            test_exact_output_lane_rejects_unknown_lane_id
      ; test_case "add-on exact-output lanes load with built-in rules" `Quick
            test_addon_exact_output_lanes_load_with_builtin_rules
      ; test_case "Curator models use the actual Addon installation" `Quick
            test_curator_models_belong_to_the_actual_installation
      ; test_case "add-on exact-output lane tables are refused where wrong" `Quick
            test_addon_exact_output_lane_tables_are_refused_where_wrong
      ; test_case "a job that follows no order leaves the refusal to the default" `Quick
            test_a_job_that_follows_no_order_leaves_the_refusal_to_the_default
      ; test_case "exact slot without a body deadline loads degraded" `Quick
            test_exact_slot_without_body_deadline_loads_degraded
      ; test_case "exact slot with a body deadline loads" `Quick
            test_exact_slot_with_body_deadline_loads
      ; test_case "exact CLI slots carry no body deadline rule" `Quick
            test_exact_cli_slots_carry_no_body_deadline_rule
      ; test_case "saving an off lane without a body deadline retains candidates" `Quick
            test_saving_off_lane_without_body_deadline_preserves_candidates
      ; test_case "saving an exact slot without a body deadline is refused" `Quick
            test_saving_an_exact_slot_without_body_deadline_is_refused
      ; test_case "an existing gap does not block an unrelated save" `Quick
            test_an_existing_gap_does_not_block_an_unrelated_save
      ; test_case "a save adding a gap names only the added one" `Quick
            test_a_save_adding_a_gap_names_only_the_added_one
      ; test_case
            "repo runtime.toml declares every mandatory exact-output lane"
            `Quick test_repo_runtime_toml_declares_mandatory_exact_output_lanes
      ; test_case
            "every discovered boot-path fixture declares the mandatory exact-output lanes"
            `Quick test_boot_path_fixtures_declare_mandatory_exact_output_lanes
      ; test_case
            "boot reports every unusable mandatory exact-output lane in one error"
            `Quick test_boot_reports_every_unusable_mandatory_exact_output_lane_at_once
      ; test_case
            "shipped configs declare a body deadline on every exact HTTP slot"
            `Quick test_shipped_configs_declare_exact_slot_body_deadlines
      ; test_case
            "release-evidence smoke lanes resolve with no environment credential"
            `Quick test_release_evidence_fixture_lanes_resolve_without_environment_credentials
      ; test_case
            "load allows a lane that mixes checkpoint owners"
            `Quick test_load_allows_a_lane_that_mixes_checkpoint_owners
      ] )
  ]
