(* A step names a service and a model, and the accounts of that service answer
   it: in an order, in an internal job and in a media seat (RFC
   models-are-accounts-and-orders, D2 to D7). *)

open Alcotest
module Schema = Runtime_schema

let errors_text errors =
  String.concat
    "\n"
    (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors)
;;

let loaded text =
  match Runtime_toml.parse_string text with
  | Ok config -> config
  | Error errors -> failf "refused:\n%s" (errors_text errors)
;;

(* The refusal names the place to repair. *)
let refused_at label ~path ~saying text =
  match Runtime_toml.parse_string text with
  | Ok _ -> failf "%s was accepted" label
  | Error errors ->
    if not
         (List.exists
            (fun (e : Runtime_toml.parse_error) ->
               String.equal e.path path && String_util.contains_substring e.message saying)
            errors)
    then failf "%s: no refusal at %s saying %S, only:\n%s" label path saying (errors_text errors)
;;

let claude_account ?(extra = "") name =
  Printf.sprintf
    "[providers.%s]\ndisplay-name = \"%s\"\nprotocol = \"claude-code\"\ncommand = \"claude\"\n%s\n"
    name
    name
    extra
;;

let own_account ?(extra = "") () =
  Printf.sprintf
    "[providers.own]\ndisplay-name = \"Own server\"\nprotocol = \"openai-compatible-http\"\n\
     endpoint = \"https://example.invalid/v1\"\n%s\n"
    extra
;;

let own_model ?(extra = "") () =
  Printf.sprintf
    "[runtime.services.own.models.\"big/model:1\"]\nmax-context = 262144\ntools-support = true\n%s\n"
    extra
;;

let own_server = own_account () ^ own_model ()

let three_accounts =
  claude_account "first"
  ^ claude_account "second" ~extra:"max-concurrent = 2\n"
  ^ claude_account "third"
  ^ own_server
;;

let used =
  "[runtime.services.claude-code]\naccounts = [\"second\", \"first\"]\nstart = \"by_keeper\"\n"
;;

let listing ?(head = "") table steps =
  Printf.sprintf
    "[%s]\n%ssteps = [\n%s]\n"
    table
    head
    (String.concat "" (List.map (fun step -> "  { " ^ step ^ " },\n") steps))
;;

let order ?(id = "main") ?head steps = listing ?head ("runtime.orders." ^ id) steps
let librarian = "runtime.exact_output_lanes.librarian_exact"
let reads_images step = Printf.sprintf "[runtime.media]\nvision_reader = { %s }\n" step

let codex_account name =
  Printf.sprintf
    "[providers.%s]\ndisplay-name = \"%s\"\nprotocol = \"codex-app-server\"\ncommand = \"codex\"\n\n"
    name
    name
;;

let sol = {|service = "codex", model = "gpt-6.2-sol", effort = "medium"|}
let opus = {|service = "claude-code", model = "claude-opus-5-6", effort = "high"|}
let own = {|service = "own", model = "big/model:1"|}

let lane (config : Schema.config) id =
  match List.find_opt (fun (lane : Schema.lane_decl) -> String.equal lane.id id) config.lane_decls with
  | Some lane -> lane.steps
  | None -> failf "no lane is called %s" id
;;

let step = testable Runtime_lane.pp_step Runtime_lane.equal_step
let in_turn runtime_ids = { Runtime_lane.runtime_ids; order = Fixed }

let binding (config : Schema.config) id =
  match List.find_opt (fun b -> String.equal (Schema.binding_key b) id) config.bindings with
  | Some binding -> binding
  | None ->
    failf "no runtime %s among %s" id (String.concat ", " (List.map Schema.binding_key config.bindings))
;;

let spec (binding : Schema.binding) = binding.spec

let window config id = (binding config id).max_context

let job (config : Schema.config) key =
  match
    List.find_opt
      (fun (job : Schema.exact_output_lane_decl) ->
         String.equal (Schema.exact_lane_key job.owner) key)
      config.exact_output_lane_decls
  with
  | Some job -> job
  | None -> failf "no job is called %s" key
;;

let own_steps config key =
  match (job config key).steps with
  | Own steps -> steps
  | Follows_default order -> failf "%s follows %s" key order.id
;;

let test_a_model_is_written_once_for_every_account () =
  let config = loaded (three_accounts ^ used ^ order [ opus; own ]) in
  check
    (list step)
    "the accounts of the service answer the step, in the order the service states"
    [ { Runtime_lane.runtime_ids = [ "second.claude-opus-5-6-high"; "first.claude-opus-5-6-high" ]
      ; order = Spread_by_keeper
      }
    ; in_turn [ "own.big-model-1" ]
    ]
    (lane config "main");
  let second = binding config "second.claude-opus-5-6-high" in
  check string "the model goes out under its own name" "claude-opus-5-6" (spec second).api_name;
  check (option int) "the account's own limit holds for each of its runtimes" (Some 2) second.max_concurrent;
  check
    (option int)
    "an account that states no limit has none"
    None
    (binding config "first.claude-opus-5-6-high").max_concurrent;
  let own = binding config "own.big-model-1" in
  match Runtime_instance.of_binding config own with
  | Error reason ->
    failf "the runtime of a step was not made: %s" (Runtime_config_error.string_of_drop_reason reason)
  | Ok runtime ->
    check string "the runtime calls the model the step names" "big/model:1" runtime.model.api_name;
    check
      bool
      "a model the file describes passes the startup check"
      true
      (Option.is_some (Runtime_instance.capabilities_for_runtime runtime))
;;

(* Spreading is over the accounts of one step, so the model an order asks first
   stays first for every Keeper. *)
let test_a_keeper_spreads_within_a_step () =
  let config = loaded (three_accounts ^ used ^ order [ opus; own ]) in
  let main = Runtime_lane.of_steps ~id:"main" (lane config "main") in
  let walk keeper_name = Runtime_lane.ordered_candidates_for ~keeper_name main in
  let second = "second.claude-opus-5-6-high"
  and first = "first.claude-opus-5-6-high"
  and own = "own.big-model-1" in
  check (list string) "one Keeper enters at the first account" [ second; first; own ] (walk "keeper-c");
  check (list string) "another at the next" [ first; second; own ] (walk "keeper-a")
;;

(* The startup check refuses an HTTP model nobody vouches for, so a model the
   file describes has to pass it as described. *)
let test_an_order_starts_the_server () =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let path = Filename.temp_file "runtime_orders" ".toml" in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      Sys.remove path)
    (fun () ->
       Out_channel.with_open_bin path (fun out ->
         output_string
           out
           (own_server
            ^ "[runtime]\ndefault = \"main\"\n[runtime.assignments]\nkeeper-a = \"main\"\n"
            ^ order [ own ]));
       match Runtime.init_default ~config_path:path with
       | Error detail -> failf "the order was refused at startup: %s" detail
       | Ok () ->
         (match Runtime.resolve_assignment "main" with
          | `Lane lane ->
            check
              (list string)
              "a Keeper given the order walks it"
              [ "own.big-model-1" ]
              (Runtime_lane.ordered_candidates lane)
          | `Missing -> fail "the order answers no Keeper"))
;;

let test_the_order_states_the_window () =
  let config =
    loaded
      (three_accounts
       ^ "[runtime]\nmax-context = 400000\n"
       ^ used
       ^ order [ opus; own ]
       ^ order ~id:"narrow" ~head:"max-context = 200000\n" [ opus; own ]
       ^ order ~id:"wide" ~head:"max-context = 1000000\n" [ opus; own ])
  in
  check (option int) "the cap of all orders" (Some 400000) (window config "first.claude-opus-5-6-high");
  check
    (option int)
    "a model that holds less than the cap"
    (Some 262144)
    (window config "own.big-model-1");
  check
    (option int)
    "an order's own window stands in place of the cap"
    (Some 1000000)
    (window config "first.claude-opus-5-6-high-max-context-1000000");
  check
    (option int)
    "and is no wider than the model"
    (Some 262144)
    (window config "own.big-model-1-max-context-1000000");
  check
    (option int)
    "a narrower one holds for every step"
    (Some 200000)
    (window config "own.big-model-1-max-context-200000")
;;

let test_two_accounts_need_their_order_stated () =
  refused_at
    "a service of three accounts that names none"
    ~path:"runtime.orders.main.steps.1"
    ~saying:"[runtime.services.claude-code]"
    (three_accounts ^ order [ opus ]);
  let named = loaded (three_accounts ^ order [ opus ^ {|, accounts = ["third"]|} ]) in
  check
    (list step)
    "a step that names its accounts needs no other order"
    [ in_turn [ "third.claude-opus-5-6-high" ] ]
    (lane named "main");
  let alone =
    loaded
      (claude_account "first" ^ claude_account "second" ~extra:"enabled = false\n" ^ order [ opus ])
  in
  check
    (list step)
    "one account that is on needs no order"
    [ in_turn [ "first.claude-opus-5-6-high" ] ]
    (lane alone "main")
;;

(* "This account first, then the rest" is two steps, and the walk still calls
   each runtime once. *)
let test_a_walk_calls_a_runtime_once () =
  let config =
    loaded
      (three_accounts
       ^ "[runtime.services.claude-code]\naccounts = [\"first\", \"second\", \"third\"]\n"
       ^ order [ opus ^ {|, accounts = ["second"]|}; opus ])
  in
  check
    (list step)
    "the account of the first step is not called again"
    [ in_turn [ "second.claude-opus-5-6-high" ]
    ; in_turn [ "first.claude-opus-5-6-high"; "third.claude-opus-5-6-high" ]
    ]
    (lane config "main");
  check int "each runtime is made once" 3 (List.length config.bindings);
  let repeated =
    loaded (three_accounts ^ used ^ order [ opus; opus ^ {|, accounts = ["second"]|} ])
  in
  check
    (list string)
    "a step whose accounts were all called above is not one nobody answers"
    []
    (List.map fst (Runtime_config_validation.steps_nobody_answers repeated))
;;

let test_a_step_waits_for_its_account () =
  let codex = {|service = "codex", model = "gpt-6.2-sol"|} in
  let config = loaded (three_accounts ^ order [ codex; own ]) in
  (match config.orders.declared with
   | [ { steps = [ waiting; answering ]; _ } ] ->
     let called (step : Runtime_schema.answered_step) =
       List.map (fun (call : Runtime_schema.step_call) -> call.runtime_id) step.calls
     in
     check (list string) "the step keeps its place" [] (called waiting);
     check
       (list (pair string string))
       "the load says which step is passed over"
       [ "runtime.orders.main.steps.1", "codex" ]
       (List.map
          (fun (step, service) -> step, Runtime_service.name service)
          (Runtime_config_validation.steps_nobody_answers config));
     check (list string) "the next one answers" [ "own.big-model-1" ] (called answering)
   | _ -> fail "the order lost a step");
  refused_at
    "an order nobody answers"
    ~path:"runtime.orders.main"
    ~saying:"codex"
    (three_accounts ^ order [ codex ])
;;

let test_a_step_says_how_the_model_reasons () =
  let config =
    loaded
      (three_accounts
       ^ order [ own; own ^ {|, effort = "low"|}; own ^ ", thinking = false" ])
  in
  let asks id = Schema.show_thinking_control (spec (binding config id)).thinking_control in
  let says = Schema.show_thinking_control in
  check
    string
    "no word on reasoning is the service's to decide"
    (says Uncontrolled)
    (asks "own.big-model-1");
  let low = binding config "own.big-model-1-low" in
  check
    (option string)
    "an effort goes out as written"
    (Some "low")
    (Option.map Llm_provider.Reasoning_effort.to_string (spec low).reasoning_effort);
  check string "and is a word on reasoning" (says As_supported) (asks "own.big-model-1-low");
  check string "the switch is off" (says (Switched false)) (asks "own.big-model-1-thinking-false")
;;

(* A faster answer uses more of the plan, so a step gets one only by saying so. *)
let test_a_codex_step_may_ask_for_a_speed () =
  let config =
    loaded (codex_account "codex" ^ order [ sol; sol ^ {|, speed = "ultrafast"|} ])
  in
  let asked id =
    match Runtime_instance.of_binding config (binding config id) with
    | Ok { Runtime_instance.execution = Runtime_execution.Codex_app_server client; _ } ->
      Option.map Runtime_speed.to_string client.speed
    | Ok _ -> failf "%s does not run on Codex" id
    | Error reason ->
      failf "the runtime of a step was not made: %s" (Runtime_config_error.string_of_drop_reason reason)
  in
  check (option string) "a step that says nothing asks for none" None (asked "codex.gpt-6.2-sol-medium");
  check
    (option string)
    "a step that says one asks Codex for it"
    (Some "ultrafast")
    (asked "codex.gpt-6.2-sol-medium-speed-ultrafast")
;;

let test_only_codex_is_asked_for_a_speed () =
  let accounts = three_accounts ^ used ^ codex_account "codex" in
  let fast step = step ^ {|, speed = "fast"|} in
  let refuse label ~saying step =
    refused_at
      label
      ~path:"runtime.orders.main.steps.1.speed"
      ~saying
      (accounts ^ order [ step ])
  in
  refuse "Claude Code" ~saying:"takes no speed" (fast opus);
  refuse "a service called over its API" ~saying:"own takes no speed" (fast own);
  refuse "a word that is no speed" ~saying:"fast, ultrafast" (sol ^ {|, speed = "warp"|});
  refused_at
    "an internal job"
    ~path:(librarian ^ ".steps.1.speed")
    ~saying:"carries no speed"
    (accounts ^ listing librarian [ fast sol ])
;;

(* The table of a model says whether it can reason, and the step says whether
   it does. *)
let test_a_step_decides_whether_a_model_reasons () =
  let told says = own_account () ^ own_model ~extra:("thinking-support = " ^ says ^ "\n") () in
  let config =
    loaded (told "true" ^ order [ own ^ {|, effort = "none"|}; own ^ {|, effort = "high"|} ])
  in
  let none = binding config "own.big-model-1-none" in
  let asked made = Schema.thinking_request (spec made) in
  check (option bool) "no effort turns the reasoning off" (Some false) (asked none);
  check (option bool) "of a model that can reason" (Some true) (spec none).thinking_support;
  check
    (option string)
    "and is not sent as a level"
    None
    (Option.map Llm_provider.Reasoning_effort.to_string (spec none).reasoning_effort);
  check
    (option bool)
    "an effort leaves it on"
    (Some true)
    (asked (binding config "own.big-model-1-high"));
  let refuse label key step =
    refused_at
      label
      ~path:("runtime.orders.main.steps.1." ^ key)
      ~saying:{|runtime.services.own.models."big/model:1".thinking-support|}
      (told "false" ^ order [ step ])
  in
  refuse "an effort of a model that does not reason" "effort" (own ^ {|, effort = "high"|});
  refuse "its switch turned on" "thinking" (own ^ ", thinking = true")
;;

(* The switch goes out with the request or the runtime does not load: a model
   told to stop reasoning never goes on without a word. *)
let test_a_switch_goes_out_or_is_refused () =
  let runtime ~facts step =
    let config = loaded (own_account () ^ own_model ~extra:facts () ^ order [ step ]) in
    match Runtime_instance.partition_bindings config config.bindings with
    | [ runtime ], [] -> runtime
    | _ -> fail "the step made something other than one runtime"
  in
  let answer (made : Runtime_instance.t) =
    match Runtime_config_validation.validate_runtime_thinking_requests [ made ] with
    | Ok () -> `Taken
    | Error (Thinking_requests_inadmissible [ { runtime_id; reason; _ } ])
      when String.equal runtime_id made.id -> `Refused reason
    | Error _ -> fail "the refusal is about something else"
  in
  let enable_thinking (made : Runtime_instance.t) =
    match made.execution with
    | Agent_core sealed ->
      let config =
        Runtime_thinking_seed.(apply (of_model made.model))
          (Runtime_account_access.api_declaration sealed)
      in
      Llm_provider.Backend_openai.build_request_assoc ~config ~messages:[] ()
      |> Yojson.Safe.Util.(
           fun body ->
             path [ "chat_template_kwargs"; "enable_thinking" ] body
             |> Fun.flip Option.bind to_bool_option)
    | Codex_app_server _ | Claude_code _ | Acp _ -> fail "the step is answered over HTTP"
  in
  let reasons = "thinking-support = true\n" in
  let control =
    "\n[runtime.services.own.models.\"big/model:1\".capabilities]\n\
     thinking-control-format = \"chat-template-kwargs\"\n"
  in
  List.iter
    (fun step ->
       let refused label facts =
         match answer (runtime ~facts step) with
         | `Refused _ -> ()
         | `Taken -> failf "%s: %s loads without a word" label step
       in
       let taken label facts ~sends =
         let made = runtime ~facts step in
         (match answer made with
          | `Taken -> ()
          | `Refused reason -> failf "%s: %s is refused: %s" label step reason);
         check (option bool) (label ^ ": " ^ step) sends (enable_thinking made)
       in
       refused "a model with no way to stop" reasons;
       refused "a model nobody says reasons" "";
       taken "a model that does not reason" "thinking-support = false\n" ~sends:None;
       taken "a model with a way to stop" (reasons ^ control) ~sends:(Some false);
       taken "a way to stop, and nothing on whether it reasons" control ~sends:(Some false))
    [ own ^ {|, effort = "none"|}; own ^ ", thinking = false" ]
;;

let test_a_step_keeps_to_the_limit_of_its_account () =
  let config =
    loaded (own_account ~extra:"max-concurrent = 1\n" () ^ own_model () ^ order [ own ])
  in
  check
    (option int)
    "the runtime of the step takes the account's"
    (Some 1)
    (binding config "own.big-model-1").max_concurrent
;;

let test_refusals_name_the_step () =
  let at key = "runtime.orders.main.steps.2" ^ key in
  let refuse label ~path ~saying step =
    refused_at label ~path ~saying (three_accounts ^ used ^ order [ own; step ])
  in
  refuse "a key no step has" ~path:(at ".efort") ~saying:"efort" (own ^ {|, efort = "high"|});
  refuse "an effort nobody knows" ~path:(at ".effort") ~saying:"huge" (own ^ {|, effort = "huge"|});
  refuse
    "a switch the client does not have"
    ~path:(at ".thinking")
    ~saying:"effort"
    {|service = "claude-code", model = "claude-opus-5-6", thinking = true|};
  refuse "a step without a model" ~path:(at ".model") ~saying:"model" {|service = "own"|};
  refuse
    "an account nobody has"
    ~path:(at ".accounts")
    ~saying:"nobody"
    (own ^ {|, accounts = ["nobody"]|});
  refuse
    "an account of another service"
    ~path:(at ".accounts")
    ~saying:"claude-code"
    (own ^ {|, accounts = ["first"]|});
  refuse
    "an account written twice"
    ~path:(at ".accounts")
    ~saying:"twice"
    (own ^ {|, accounts = ["own", "own"]|});
  refuse
    "a step nobody is to answer"
    ~path:(at ".accounts")
    ~saying:"one at least"
    (own ^ ", accounts = []");
  refuse
    "an effort with thinking switched off"
    ~path:(at ".thinking")
    ~saying:"keep one"
    (own ^ {|, effort = "high", thinking = false|});
  refuse
    "a value the client's own request has no place for"
    ~path:(at ".temperature")
    ~saying:"takes no temperature"
    {|service = "claude-code", model = "claude-opus-5-6", temperature = 0.2|};
  refuse
    "a value the account's wire has no field for"
    ~path:(at ".repeat-penalty")
    ~saying:"Ollama"
    (own ^ ", repeat-penalty = 1.1");
  refuse
    "a sampling value the model is not said to take"
    ~path:(at ".top-k")
    ~saying:{|runtime.services.own.models."big/model:1".capabilities.supports-top-k|}
    (own ^ ", top-k = 40");
  refuse
    "two models that come to one runtime"
    ~path:(at "")
    ~saying:"runtime.orders.main.steps.1"
    {|service = "own", model = "big/model/1"|}
;;

(* A file that names no service yet may call an HTTP account what it likes. *)
let test_a_client's_name_is_the_client's () =
  let account =
    "[providers.codex]\nprotocol = \"openai-compatible-http\"\nendpoint = \"https://example.invalid/v1\"\n"
  in
  check int "without an order the account loads" 1 (List.length (loaded account).providers);
  refused_at
    "an HTTP account a step cannot reach"
    ~path:"providers.codex"
    ~saying:"official client"
    (account ^ own_server ^ order [ own ])
;;

let test_a_cap_holds_outside_the_orders () =
  let cap = "[runtime]\nmax-context = 100000\n" in
  List.iter
    (fun (label, steps) ->
       check
         (option int)
         label
         (Some 100000)
         (window (loaded (own_server ^ cap ^ steps)) "own.big-model-1"))
    [ "it holds for a job", listing librarian [ own ]; "and for a media seat", reads_images own ]
;;

(* The walk of a job is the calls of its steps, and a model an order also asks
   for is called by the same runtime. Only the second Claude account says how
   many of it run at once, and the server says nothing of its time. *)
let test_a_job_calls_its_steps_in_turn () =
  let config =
    loaded
      (three_accounts
       ^ used
       ^ order [ opus ]
       ^ listing
           librarian
           ~head:"max_output_tokens = 8000\n"
           [ own; opus ^ {|, accounts = ["second", "first"]|} ]
       ^ listing {|runtime.addon_exact_lanes."operator-quiz".author|} [ opus ])
  in
  check
    (list string)
    "every account of a step before the next step"
    [ "own.big-model-1"; "second.claude-opus-5-6-high"; "first.claude-opus-5-6-high" ]
    (job config "librarian_exact").slot_ids;
  check
    (list string)
    "a step that names no account goes to the ones that take jobs"
    [ "second.claude-opus-5-6-high" ]
    (job config "operator-quiz/author").slot_ids;
  check int "each runtime is made once" 3 (List.length config.bindings)
;;

let test_a_media_seat_calls_one_account () =
  let config =
    loaded
      (claude_account "first" ~extra:"enabled = false\n"
       ^ claude_account "second"
       ^ claude_account "third"
       ^ own_server
       ^ "[runtime.services.claude-code]\naccounts = [\"first\", \"second\", \"third\"]\n"
       ^ reads_images opus)
  in
  check
    (option string)
    "the first that is on"
    (Some "second.claude-opus-5-6-high")
    config.media.vision_reader
;;

(* A save refuses a job that is on and that nobody answers, and a start goes on
   without it, so reading keeps the job either way. *)
let test_a_job_may_wait_for_an_account () =
  let codex = {|service = "codex", model = "gpt-6.2-sol"|} in
  let off = own_account ~extra:"enabled = false\n" () ^ own_model () in
  let waiting = loaded (off ^ listing librarian [ own; codex ]) in
  check int "a job that is on keeps its steps" 2 (List.length (own_steps waiting "librarian_exact"));
  refused_at
    "a media seat whose account is off"
    ~path:"runtime.media.vision_reader"
    ~saying:"own"
    (off ^ reads_images own);
  let idle = loaded (off ^ listing librarian ~head:"enabled = false\n" [ own; codex ]) in
  check int "a job that is off keeps its steps" 2 (List.length (own_steps idle "librarian_exact"));
  check
    (list string)
    "and the load has nothing to say of them"
    []
    (List.map fst (Runtime_config_validation.steps_nobody_answers idle))
;;

let default_is_main = "[runtime]\ndefault = \"main\"\n"

(* Whoever chose no model for a job gets the one the Keepers start with, by the
   accounts that can do a job: a client that says how many of it run at once,
   and an HTTP account that says how long an answer may take. *)
let test_a_job_that_names_no_model_follows_the_default_order () =
  let accounts =
    claude_account "first"
    ^ claude_account "second" ~extra:"max-concurrent = 2\n"
    ^ claude_account "third" ~extra:"max-concurrent = 2\nenabled = false\n"
    ^ own_account ~extra:"exact-body-timeout-s = 120.0\n" ()
    ^ own_model ()
    ^ "[runtime.services.claude-code]\naccounts = [\"first\", \"third\", \"second\"]\n"
  in
  let config =
    loaded
      (default_is_main
       ^ accounts
       ^ order [ opus; own ]
       ^ order ~id:"night" [ own ]
       ^ Printf.sprintf "[%s]\nmax_output_tokens = 8000\n" librarian
       ^ "[runtime.exact_output_lanes.candle_appraiser]\nenabled = false\n"
       ^ "[runtime.addon_exact_lanes.quiz.grade]\n"
       ^ listing "runtime.exact_output_lanes.verifier_exact" [ own ])
  in
  let of_the_default = [ "second.claude-opus-5-6-high"; "own.big-model-1" ] in
  check
    (list (triple string bool (list string)))
    "with a table and without one; a job with a step of its own does not"
    [ "board_attention_exact", true, of_the_default
    ; "candle_appraiser", true, of_the_default
    ; "hitl_auto_judge", true, of_the_default
    ; "librarian_exact", true, of_the_default
    ; "quiz/grade", true, of_the_default
    ; "verifier_exact", false, [ "own.big-model-1" ]
    ; "workspace_memory_curator", true, of_the_default
    ; "workspace_memory_reader", true, of_the_default
    ]
    (List.map
       (fun (job : Schema.exact_output_lane_decl) ->
          Schema.exact_lane_key job.owner, Schema.follows_default job, job.slot_ids)
       config.exact_output_lane_decls
     |> List.sort compare);
  check bool "one turned off stays off" false
    (job config "candle_appraiser").enabled;
  let reader text =
    (job (loaded (default_is_main ^ own_server ^ order [ own ] ^ text)) "workspace_memory_reader").enabled
  in
  let its_table = "[runtime.exact_output_lanes.workspace_memory_reader]\n" in
  check (list bool) "the shared memory reader runs for the word of its table alone"
    [ false; false; false; true ]
    [ reader ""
    ; reader its_table
    ; reader (its_table ^ "enabled = false\n")
    ; reader (its_table ^ "enabled = true\n")
    ];
  check (option int) "a limit is the job's own" (Some 8000)
    (job config "librarian_exact").max_output_tokens;
  check
    (list string)
    "the steps are listed once, at the default order"
    [ "main"; "night"; "verifier_exact" ]
    (List.map
       (fun ((place : Schema.step_place), _) ->
          match place with
          | Order name -> name
          | Job owner -> Schema.exact_lane_key owner
          | Seat seat -> Schema.media_seat_key seat)
       (Schema.steps_by_place config))
;;

let test_only_an_order_is_followed () =
  let undecided = loaded (own_server ^ order [ own ] ^ Printf.sprintf "[%s]\n" librarian) in
  check bool "without a default a job follows none" false
    (Schema.follows_default (job undecided "librarian_exact"));
  let memory = "librarian_memory" in
  let config text = loaded (default_is_main ^ own_server ^ order [ own ] ^ text) in
  let is_there config =
    List.exists
      (fun (job : Schema.exact_output_lane_decl) ->
         String.equal (Schema.exact_lane_key job.owner) memory)
      config.Schema.exact_output_lane_decls
  in
  check bool "a job that has to state its limit waits for it" false (is_there (config ""));
  check bool "and follows once it does" true
    (Schema.follows_default
       (job
          (config
             (Printf.sprintf "[runtime.exact_output_lanes.%s]\nmax_output_tokens = 8192\n" memory))
          memory))
;;

let test_refusals_name_the_job_or_the_seat () =
  let wrong = own ^ {|, effort = "huge"|} in
  refused_at
    "a step of a job"
    ~path:(librarian ^ ".steps.2.effort")
    ~saying:"huge"
    (own_server ^ listing librarian [ own; wrong ]);
  refused_at
    "the step of a media seat"
    ~path:"runtime.media.vision_reader.effort"
    ~saying:"huge"
    (own_server ^ reads_images wrong)
;;

(* A table or a key nobody reads would look like a setting that is in force. *)
let test_refusals_name_the_table () =
  let main = "runtime.orders.main" in
  let service = "runtime.services.own" in
  let model = service ^ ".models.small" in
  List.iter
    (fun (label, path, saying, text) -> refused_at label ~path ~saying (own_server ^ text))
    [ "a table of [runtime] nobody reads", "runtime.profile", "profile", "[runtime.profile]\nnote = 1\n"
    ; "a key no order has", main ^ ".note", "note", order ~head:"note = 1\n" [ own ]
    ; "an order without a step", main ^ ".steps", "one at least", order []
    ; "a key no service has", service ^ ".note", "note", Printf.sprintf "[%s]\nnote = 1\n" service
    ; ( "a start nobody knows"
      , service ^ ".start"
      , "by_keeper"
      , Printf.sprintf "[%s]\nstart = \"round_robin\"\n" service )
    ; ( "a key no model has"
      , model ^ ".note"
      , "note"
      , Printf.sprintf "[%s]\ntools-support = true\nnote = 1\n" model )
    ; "a key no job has", librarian ^ ".note", "note", listing ~head:"note = 1\n" librarian [ own ]
    ; ( "a seat that names a runtime"
      , "runtime.media.vision_reader"
      , {|a step must be a table: { service = "…", model = "…" }|}
      , "[runtime.media]\nvision_reader = \"own.big-model-1\"\n" )
    ]
;;

(* MASC writes the request of a job for its one question. A value it left out
   without a word would look like one that is in force. *)
let test_a_job_refuses_a_value_it_does_not_send () =
  let warm = own ^ ", temperature = 0.2" in
  refused_at
    "a value of a turn"
    ~path:(librarian ^ ".steps.1.temperature")
    ~saying:"carries no temperature"
    (own_server ^ listing librarian [ warm ]);
  refused_at
    "what MASC does with a conversation"
    ~path:(librarian ^ ".steps.1.tail-window-messages")
    ~saying:"carries no tail-window-messages"
    (three_accounts ^ used ^ listing librarian [ opus ^ ", tail-window-messages = 40" ]);
  let review = "runtime.exact_output_lanes.verifier_exact" in
  check
    int
    "a completion review goes out like a turn"
    1
    (List.length (loaded (own_server ^ listing review [ warm ])).bindings)
;;

let () =
  run
    "runtime_orders"
    [ ( "orders"
      , [ test_case "a model is written once for every account" `Quick
            test_a_model_is_written_once_for_every_account
        ; test_case "a Keeper spreads within a step" `Quick test_a_keeper_spreads_within_a_step
        ; test_case "an order starts the server" `Quick test_an_order_starts_the_server
        ; test_case "the order states the window" `Quick test_the_order_states_the_window
        ; test_case "two accounts need their order stated" `Quick
            test_two_accounts_need_their_order_stated
        ; test_case "a walk calls a runtime once" `Quick test_a_walk_calls_a_runtime_once
        ; test_case "a step waits for its account" `Quick test_a_step_waits_for_its_account
        ; test_case "a step says how the model reasons" `Quick test_a_step_says_how_the_model_reasons
        ; test_case "a Codex step may ask for a speed" `Quick test_a_codex_step_may_ask_for_a_speed
        ; test_case "only Codex is asked for a speed" `Quick test_only_codex_is_asked_for_a_speed
        ; test_case "a step decides whether a model reasons" `Quick
            test_a_step_decides_whether_a_model_reasons
        ; test_case "a switch goes out or is refused" `Quick test_a_switch_goes_out_or_is_refused
        ; test_case
            "a step keeps to the limit of its account"
            `Quick
            test_a_step_keeps_to_the_limit_of_its_account
        ; test_case "refusals name the step" `Quick test_refusals_name_the_step
        ; test_case "refusals name the table" `Quick test_refusals_name_the_table
        ; test_case "a client's name is the client's" `Quick test_a_client's_name_is_the_client's
        ; test_case "a cap holds for a job and for a media seat" `Quick test_a_cap_holds_outside_the_orders
        ] )
    ; ( "jobs and media seats"
      , [ test_case "a job calls its steps in turn" `Quick test_a_job_calls_its_steps_in_turn
        ; test_case "a media seat calls one account" `Quick test_a_media_seat_calls_one_account
        ; test_case
            "a job may wait for an account"
            `Quick
            test_a_job_may_wait_for_an_account
        ; test_case
            "a job that names no model follows the default order"
            `Quick
            test_a_job_that_names_no_model_follows_the_default_order
        ; test_case "only an order is followed" `Quick test_only_an_order_is_followed
        ; test_case
            "refusals name the job or the seat"
            `Quick
            test_refusals_name_the_job_or_the_seat
        ; test_case
            "a job refuses a value it does not send"
            `Quick
            test_a_job_refuses_a_value_it_does_not_send
        ] )
    ]
;;
