(* What loading says of the steps of a file against the catalog: every one
   names a service that exists, a model whose window somebody states, and an
   effort the model takes (RFC models-are-accounts-and-orders, D4, D5, D7 and
   D8). *)

open Alcotest

(* [roomy] is one model at two windows: Claude Code takes what the API takes,
   and Codex less than the Responses API does. *)
let catalog =
  {|
[[providers]]
id = "claude"
aliases = ["anthropic"]
kind = "anthropic"
base_url = "https://claude.invalid"
request_path = "/v1/messages"
auth = "api-key"
capabilities_base = "anthropic"
serves_bare_models = ["roomy"]

[[providers]]
id = "wire"
kind = "openai_compat"
base_url = "https://wire.invalid/v1"
request_path = "/chat/completions"
auth = "api-key"
capabilities_base = "openai_chat_extended"

[[models]]
model_id = "roomy"
suggested_clients = ["claude_code"]
base = "anthropic"
anthropic_thinking_control = "always_adaptive"
max_context_tokens = 1000000
accepted_reasoning_efforts = ["low", "high"]

[[models]]
model_id = "short"
suggested_clients = ["codex"]
base = "openai_chat_extended"
max_context_tokens = 272000
accepted_reasoning_efforts = ["low", "medium"]

[[models]]
model_id = "short"
provider_name = "wire"
supports_image_input = false
base = "openai_chat_extended"
thinking_control_format = "reasoning_effort"
supports_reasoning = true
max_context_tokens = 1050000
accepted_reasoning_efforts = ["low", "high"]

[[models]]
model_id = "toolless"
provider_name = "wire"
base = "openai_chat_extended"
supports_tools = false
max_context_tokens = 131072

[[models]]
model_id = "unranked"
provider_name = "wire"
base = "openai_chat_extended"
max_context_tokens = 131072

[[models]]
model_id = "unmeasured"
provider_name = "wire"
base = "openai_chat_extended"
supports_reasoning = true
thinking_control_format = "none"

[[models]]
model_id = "speaking"
provider_name = "wire"
task = "speech"

[[models]]
model_id = "renowned"
provider_name = "wire"
supported_models = ["renowned-latest"]
base = "openai_chat_extended"
max_context_tokens = 131072

[[providers]]
id = "gemini"
kind = "gemini"
base_url = "https://gemini.invalid"
request_path = ""
auth = "api-key"
capabilities_base = "gemini"

[[models]]
model_id = "starlight"
provider_name = "gemini"
max_context_tokens = 1048576

# One provider on two wires, each with a preset of its own.
[[providers]]
id = "cloud"
kind = "ollama"
identity_kinds = ["ollama", "openai_compat"]
capabilities_base_by_identity_kind = { openai_compat = "ollama_cloud_v1" }
base_url = "https://cloud.invalid"
request_path = "/api/chat"
auth = "api-key"
capabilities_base = "ollama_cloud"

[[models]]
model_id = "hosted"
provider_name = "cloud"
max_context_tokens = 131072

[[models]]
model_id = "seeing"
provider_name = "cloud"
supports_image_input = true
max_context_tokens = 131072

[[models]]
model_id = "drawing"
provider_name = "cloud"
image_output = "in_turn_openai_chat_modalities"
max_context_tokens = 131072

[[models]]
model_id = "unthinking"
provider_name = "cloud"
supports_reasoning = false
thinking_control_format = "none"
max_context_tokens = 131072

[[providers]]
id = "router"
kind = "openai_compat"
base_url = "https://router.invalid/v1"
request_path = "/chat/completions"
auth = "api-key"
capabilities_base = "openrouter"

[[providers]]
id = "plan"
kind = "glm"
base_url = "https://plan.invalid/v4"
request_path = "/chat/completions"
auth = "api-key"
capabilities_base = "glm"

[[models]]
model_id = "switched"
provider_name = "plan"
base = "glm"
thinking_control_format = "thinking_object_only"
max_context_tokens = 131072

[[models]]
model_id = "always-on"
provider_name = "plan"
base = "glm"
thinking_control_format = "none"
max_context_tokens = 131072
|}
;;

let with_catalog test () =
  let previous = Llm_provider.Catalog_snapshot.current () in
  (match Llm_provider.Model_catalog.of_toml_string ~source:"order admission" catalog with
   | Error detail -> fail detail
   | Ok models ->
     (match Llm_provider.Catalog_snapshot.of_model_catalog (Some models) with
      | Error error -> fail (Llm_provider.Catalog_snapshot.error_to_string error)
      | Ok snapshot -> Llm_provider.Catalog_snapshot.publish snapshot));
  Fun.protect ~finally:(fun () -> Llm_provider.Catalog_snapshot.publish previous) test
;;

let accounts =
  {|
[providers.subscription]
display-name = "Subscription"
protocol = "claude-code"
command = "claude"
max-concurrent = 1

[providers.codex-one]
display-name = "Codex"
protocol = "codex-app-server"
command = "codex"
max-concurrent = 2

[providers.wire]
display-name = "Wire"
protocol = "openai-compatible-http"
endpoint = "https://wire.invalid/v1"

[providers.own]
display-name = "Own server"
protocol = "openai-compatible-http"
endpoint = "https://own.invalid/v1"

[runtime.services.own.models.local]
max-context = 65536
tools-support = true
|}
;;

let config ?(runtime = "") ?(head = "") steps =
  Printf.sprintf
    "%s\n[runtime]\ndefault = \"main\"\n%s\n[runtime.orders.main]\n%ssteps = [\n%s]\n"
    accounts
    runtime
    head
    (String.concat "" (List.map (fun step -> "  { " ^ step ^ " },\n") steps))
;;

let parsed text =
  match Runtime_toml.parse_string text with
  | Ok config -> config
  | Error errors ->
    failf
      "not read: %s"
      (String.concat
         "; "
         (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors))
;;

let load text = Runtime_config_load.runtimes_of_config (parsed text)
let describe failure = Runtime_config_error.to_diagnostic_text ~config_path:"runtime.toml" failure

let windows text =
  match load text with
  | Error failure -> failf "refused: %s" (describe failure)
  | Ok runtimes ->
    List.map
      (fun (runtime : Runtime_instance.t) ->
         runtime.id, Runtime_instance.max_context_of_runtime runtime)
      runtimes
;;

(* The keys the refusals send the operator to. *)
let faults text =
  match load text with
  | Ok _ -> []
  | Error (Runtime_config_error.Orders_refused refusals) ->
    List.map
      (fun refusal -> (Runtime_config_error.error_of_order_refusal refusal).path)
      refusals
  | Error failure -> failf "refused for another reason: %s" (describe failure)
;;

let refused text =
  match faults text with
  | [] -> fail "the order was accepted"
  | _ :: _ as keys -> keys
;;

let roomy = {|service = "claude-code", model = "roomy"|}
let short = {|service = "codex", model = "short"|}
let wired = {|service = "wire", model = "short"|}
let local = {|service = "own", model = "local"|}
let toolless = {|service = "wire", model = "toolless"|}

let test_each_service_has_its_own_window () =
  check
    (list (pair string int))
    "with no cap, what the catalog says of the model at that service"
    [ "subscription.roomy", 1000000
    ; "codex-one.short", 272000
    ; "wire.short", 1050000
    ; "own.local", 65536
    ]
    (windows (config [ roomy; short; wired; local ]));
  check
    (list (pair string int))
    "the cap holds where the model takes more"
    [ "subscription.roomy", 400000
    ; "codex-one.short", 272000
    ; "wire.short", 400000
    ; "own.local", 65536
    ]
    (windows (config ~runtime:"max-context = 400000\n" [ roomy; short; wired; local ]))
;;

let at key = "runtime.orders.main.steps.2" ^ key

let test_a_fault_names_its_step () =
  let refuse label ~path step = check (list string) label [ path ] (refused (config [ roomy; step ])) in
  refuse "a service nobody has" ~path:(at ".service") {|service = "nobody", model = "roomy"|};
  refuse
    "a service written as an alias of the catalog"
    ~path:(at ".service")
    {|service = "anthropic", model = "roomy"|};
  refuse
    "a model nobody describes"
    ~path:(at ".model")
    {|service = "claude-code", model = "unheard-of"|};
  refuse
    "a model of the catalog on a server the catalog does not know"
    ~path:(at ".model")
    {|service = "own", model = "short"|};
  refuse "an effort the client's model does not take" ~path:(at ".effort") (short ^ {|, effort = "high"|});
  refuse "an effort the API's model does not take" ~path:(at ".effort") (wired ^ {|, effort = "medium"|});
  refuse
    "reasoning turned off on a wire whose levels do not include it"
    ~path:(at ".effort")
    (wired ^ {|, effort = "none"|});
  check
    (list string)
    "every fault at once"
    [ "runtime.orders.main.steps.1.model"; "runtime.orders.main.steps.2.effort" ]
    (refused
       (config [ {|service = "claude-code", model = "unheard-of"|}; short ^ {|, effort = "high"|} ]))
;;

(* What the step says of thinking goes out with the request or the step is
   refused, and the refusal says what is missing from the model's table. *)
let test_thinking_the_request_cannot_carry () =
  let refuse label ~key ~saying ?(facts = "") step =
    match load (Printf.sprintf "%s%s" (config [ roomy; step ]) facts) with
    | Error (Runtime_config_error.Orders_refused [ refusal ]) ->
      let { path; message } : Runtime_toml.parse_error =
        Runtime_config_error.error_of_order_refusal refusal
      in
      check string label (at key) path;
      check bool (label ^ ": " ^ message) true (String_util.contains_substring message saying)
    | Error failure -> failf "%s: refused for another reason: %s" label (describe failure)
    | Ok _ -> failf "%s was accepted" label
  in
  let off = {|service = "own", model = "thinker", thinking = false|} in
  let high = {|service = "own", model = "thinker", effort = "high"|} in
  let thinker = "\n[runtime.services.own.models.thinker]\nmax-context = 65536\ntools-support = true\n" in
  let capabilities = "[runtime.services.own.models.thinker.capabilities]\n" in
  refuse
    "a model nobody says reasons"
    ~key:".thinking"
    ~saying:"thinking-support in [runtime.services.own.models.thinker]"
    ~facts:thinker
    off;
  refuse
    "a model with no way to stop"
    ~key:".thinking"
    ~saying:"thinking-control-format in [runtime.services.own.models.thinker.capabilities]"
    ~facts:(thinker ^ "thinking-support = true\n")
    off;
  refuse
    "a level of a model that lists none"
    ~key:".effort"
    ~saying:"accepted-reasoning-efforts in [runtime.services.own.models.thinker.capabilities]"
    ~facts:thinker
    high;
  refuse
    "a level no field of the request carries"
    ~key:".effort"
    ~saying:"thinking-control-format in [runtime.services.own.models.thinker.capabilities]"
    ~facts:(thinker ^ capabilities ^ "accepted-reasoning-efforts = [\"low\", \"high\"]\n")
    high;
  refuse
    "a model that always thinks"
    ~key:".thinking"
    ~saying:"cannot disable always-on adaptive thinking; leave it out of the step"
    ~facts:"\n[providers.claude]\nprotocol = \"messages-http\"\nendpoint = \"https://claude.invalid\"\n"
    {|service = "claude", model = "roomy", thinking = false|};
  check
    (list (pair string int))
    "a model with one"
    [ "own.thinker-thinking-false", 65536 ]
    (windows
       (config [ off ]
        ^ thinker
        ^ "thinking-support = true\n[runtime.services.own.models.thinker.capabilities]\n\
           thinking-control-format = \"chat-template-kwargs\"\n"))
;;

(* The client's own flags bound what a step may ask, whoever lists the levels
   of the model. *)
let test_claude_code_has_levels_of_its_own () =
  let described =
    "[runtime.services.claude-code.models.newer]\nmax-context = 500000\n\n\
     [runtime.services.claude-code.models.calm]\nmax-context = 500000\n\
     [runtime.services.claude-code.models.calm.capabilities]\n\
     accepted-reasoning-efforts = [\"none\", \"low\", \"ultra\"]\n"
  in
  let newer = {|service = "claude-code", model = "newer"|} in
  let calm = {|service = "claude-code", model = "calm"|} in
  check
    (list (pair string int))
    "a level of a model without a list, and thinking turned off where the list has it"
    [ "subscription.newer-max", 500000; "subscription.calm-none", 500000 ]
    (windows (described ^ config [ newer ^ {|, effort = "max"|}; calm ^ {|, effort = "none"|} ]));
  let refuse label step =
    check (list string) label [ at ".effort" ] (refused (described ^ config [ newer; step ]))
  in
  refuse "a level the client has no flag for" (newer ^ {|, effort = "ultra"|});
  refuse "the same level, stated by the table" (calm ^ {|, effort = "ultra"|});
  refuse "a model that thinks by its row" (roomy ^ {|, effort = "none"|});
  refuse "a model nobody says can stop" (newer ^ {|, effort = "none"|})
;;

(* An ACP client says which levels it takes when a session starts, so a save
   cannot tell. *)
let test_an_acp_step_waits_for_its_session () =
  let grok =
    "[providers.grok]\nprotocol = \"acp\"\ndriver = \"grok_build\"\ncommand = \"grok\"\n\n\
     [runtime.services.grok_build.models.quick]\nmax-context = 200000\n"
  in
  check
    (list (pair string int))
    "any level is written as asked"
    [ "grok.quick-max", 200000 ]
    (windows (grok ^ config [ {|service = "grok_build", model = "quick", effort = "max"|} ]))
;;

(* The same faults, sent to the job and its step or to the seat. *)
let test_a_fault_names_its_job_or_seat () =
  let librarian = "runtime.exact_output_lanes.librarian_exact" in
  check
    (list string)
    "every fault at once, a job that is off included"
    [ librarian ^ ".steps.2.service"
    ; librarian ^ ".steps.3.model"
    ; librarian ^ ".steps.4.effort"
    ; "runtime.exact_output_lanes.verifier_exact.steps.1.model"
    ; "runtime.media.vision_reader.effort"
    ]
    (refused
       (config [ roomy ]
        ^ Printf.sprintf
            {|
[runtime.exact_output_lanes.librarian_exact]
steps = [
  { %s },
  { service = "nobody", model = "roomy" },
  { service = "own", model = "short" },
  { %s, effort = "high" },
]

[runtime.exact_output_lanes.verifier_exact]
enabled = false
steps = [{ service = "claude-code", model = "unheard-of" }]

[runtime.media]
vision_reader = { %s, effort = "medium" }
|}
            roomy
            short
            wired));
  check
    (list string)
    "a window below the client's least"
    [ librarian ^ ".steps.1" ]
    (refused
       (accounts
        ^ Printf.sprintf "[runtime]\nmax-context = 50000\n[%s]\nsteps = [{ %s }]\n" librarian roomy))
;;

(* An order takes any answer. A job asks for one in a form it states, a review
   for a model that takes the tools MASC hands it, and a seat for one that reads
   or makes images. *)
let test_a_place_needs_a_model_that_does_its_work () =
  let librarian = "runtime.exact_output_lanes.librarian_exact" in
  let fresh = {|service = "wire", model = "fresh"|} in
  let text ?(facts = "") () =
    Printf.sprintf
      "[runtime.services.wire.models.fresh]\nmax-context = 65536\ntools-support = true\n%s" facts
    ^ config [ roomy; short; wired; local; fresh ]
    ^ Printf.sprintf
        {|
[%s]
steps = [{ %s }, { %s }, { %s }]

[runtime.exact_output_lanes.verifier_exact]
steps = [{ %s }, { %s }]

[runtime.media]
vision_reader = { %s }
image_generator = { %s }
|}
        librarian
        wired
        local
        fresh
        wired
        toolless
        wired
        roomy
  in
  let others =
    [ "runtime.exact_output_lanes.verifier_exact.steps.2.model"
    ; "runtime.media.vision_reader.model"
    ; "runtime.media.image_generator.model"
    ]
  in
  check
    (list string)
    "a server the catalog does not know, a model nobody describes, a judge that takes no tools, \
     and models without images"
    ([ librarian ^ ".steps.2.service"; librarian ^ ".steps.3.model" ] @ others)
    (refused (text ()));
  check
    (list string)
    "a model the file describes in full does the job"
    ((librarian ^ ".steps.2.service") :: others)
    (refused
       (text
          ~facts:
            {|
[runtime.services.wire.models.fresh.capabilities]
accepted-reasoning-efforts = ["low"]
supports-response-format-json = true
supports-structured-output = false
max-output-tokens = 8192
|}
          ()))
;;

(* The catalog knows the service, and the file has no account of it. *)
let absent = {|service = "claude", model = "roomy"|}

let test_a_job_that_is_on_needs_an_account () =
  let librarian = "runtime.exact_output_lanes.librarian_exact" in
  let text head =
    config [ roomy ] ^ Printf.sprintf "\n[%s]\n%ssteps = [{ %s }]\n" librarian head absent
  in
  check (list string) "one that is on" [ librarian ] (refused (text ""));
  check int "one that is off may wait" 1 (List.length (windows (text "enabled = false\n")))
;;

(* Each call of a job starts a client process, and the account says how many
   may run. One that is off starts none. *)
let test_a_job_starts_a_client_within_its_seats () =
  let text seats =
    Printf.sprintf
      {|
[providers.resting]
protocol = "claude-code"
command = "claude"
enabled = false

[providers.subscription]
protocol = "claude-code"
command = "claude"
%s
[runtime]
default = "main"

[runtime.orders.main]
steps = [{ %s }]

[runtime.services.claude-code]
accounts = ["resting", "subscription"]

[runtime.exact_output_lanes.librarian_exact]
steps = [{ %s }]
|}
      seats
      roomy
      roomy
  in
  (match load (text "") with
   | Error (Runtime_config_error.Exact_lane_cli_slot_seats_undeclared undeclared) ->
     check
       string
       "the refusal names the key of the account"
       "providers.subscription.max-concurrent"
       (Runtime_config_error.error_of_undeclared_seats undeclared).path
   | Error failure -> failf "refused for another reason: %s" (describe failure)
   | Ok _ -> fail "a job was given a client with no seats");
  check
    (list (pair string int))
    "with seats the job has its runtime"
    [ "subscription.roomy", 1000000 ]
    (windows (text "max-concurrent = 2\n"))
;;

let test_a_step_is_judged_before_its_account_comes () =
  check
    (list string)
    "no account answers for the service yet"
    [ at ".effort" ]
    (refused (config [ roomy; {|service = "claude", model = "roomy", effort = "medium"|} ]))
;;

let test_a_window_the_client_does_not_take () =
  check
    (list string)
    "an order's cap below the client's least window"
    [ "runtime.orders.main.steps.1" ]
    (refused (config ~head:"max-context = 50000\n" [ roomy ]));
  let of_its_own =
    config [ roomy ]
    ^ {|
[providers.small]
display-name = "Small"
protocol = "claude-code"
command = "claude"
max-context = 50000
|}
  in
  match Runtime_toml.parse_string of_its_own with
  | Ok _ -> fail "an account came with a window its client does not take"
  | Error errors ->
    check
      (list string)
      "and one an account states, before any step asks it"
      [ "providers.small.max-context" ]
      (List.map (fun (error : Runtime_toml.parse_error) -> error.path) errors)
;;

let test_a_service_table_nobody_reads () =
  check
    (list string)
    "a service written another way"
    [ "runtime.services.claude_code" ]
    (refused ("[runtime.services.claude_code]\nstart = \"by_keeper\"\n" ^ config [ roomy ]))
;;

(* A new build can come with a catalog that refuses a step the last one took. *)
let gone = {|service = "claude-code", model = "renamed"|}

let with_file use =
  let loaded = Runtime_config_commit.For_testing.snapshot () in
  let path = Filename.temp_file "order-admission" ".toml" in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore loaded;
      Sys.remove path)
    (fun () ->
       let write text = Out_channel.with_open_bin path (fun channel -> output_string channel text) in
       use ~path ~write)
;;

let step_path number key = Printf.sprintf "runtime.orders.main.steps.%d%s" number key

let passed_over () =
  List.map
    (fun refusal -> (Runtime_config_error.error_of_order_refusal refusal).path)
    (Runtime.steps_passed_over ())
  |> List.sort String.compare
;;

(* The health of the server is degraded for this alone, and names these. *)
let check_health cause paths =
  let open Yojson.Safe.Util in
  let report = Runtime.startup_report_to_yojson () in
  check
    (list string)
    "why the server says it is degraded"
    [ cause ]
    (report |> member "status_reasons" |> to_list |> List.map to_string);
  check
    (list string)
    "what it names"
    paths
    (report |> member cause |> to_list
     |> List.map (fun named -> named |> member "path" |> to_string)
     |> List.sort String.compare)
;;

let test_the_health_of_a_table_nobody_reads () =
  with_file (fun ~path ~write ->
    write ("[runtime.services.claude_code]\nstart = \"by_keeper\"\n" ^ config [ roomy ]);
    match Runtime.init_default_degraded_report ~config_path:path with
    | Error error ->
      failf "the server did not come up: %s" error
    | Ok () ->
      check_health "service_tables_unread" [ "runtime.services.claude_code" ])
;;

(* The server walks past the step as long as the order has another. *)
let test_a_server_comes_up_past_a_refused_step () =
  with_file (fun ~path ~write ->
    let come_up steps =
      write (config steps);
      Runtime.init_default_degraded_report ~config_path:path
    in
    (match come_up [ gone; short ] with
     | Error error ->
       failf "the server did not come up: %s" error
     | Ok () ->
       (match Runtime.resolve_assignment "main" with
        | `Lane lane ->
          check
            (list string)
            "the order answers from its next step"
            [ "codex-one.short" ]
            (Runtime_lane.ordered_candidates lane)
        | `Missing -> fail "the order is gone");
       check
         (list string)
         "and the server can say which step it goes past"
         [ step_path 1 ".model" ]
         (passed_over ());
       check_health "steps_passed_over" (passed_over ()));
    match come_up [ gone ] with
    | Ok () ->
      fail "an order with nobody to answer came up"
    | Error error ->
      check
        bool
        "the refusal names the step"
        true
        (String_util.contains_substring
           error
           (step_path 1 ".model")))
;;

(* A probe measures what the server would get, so it needs no better file. *)
let test_a_probe_comes_up_where_the_server_does () =
  with_file (fun ~path ~write ->
    write (config [ gone; short ]);
    check
      (result unit string)
      "the probe comes up"
      (Ok ())
      (Runtime_model_catalog_boot.init_standalone ~config_path:path);
    check
      (list string)
      "past the step that the server goes past"
      [ step_path 1 ".model" ]
      (passed_over ()))
;;

(* The same for a job and a seat. One left with nobody to call is unavailable by
   itself: the others work, and the file takes other changes. *)
let test_a_server_comes_up_without_a_job () =
  with_file (fun ~path ~write ->
    let come_up text =
      write (config [ roomy ] ^ text);
      Runtime.init_default_degraded_report ~config_path:path
    in
    let jobs =
      Printf.sprintf
        {|
[runtime.exact_output_lanes.librarian_exact]
steps = [{ %s }]

[runtime.exact_output_lanes.verifier_exact]
steps = [{ %s }]

[runtime.exact_output_lanes.board_attention_exact]
steps = [{ %s }, { %s }]

[runtime.exact_output_lanes.workspace_memory_curator]
enabled = false
steps = [{ %s }]
|}
        gone
        absent
        gone
        short
        gone
    in
    (match come_up jobs with
     | Error error ->
       failf "the server did not come up: %s" error
     | Ok () ->
       check
         (list string)
         "the job with no other step, and the one no account answers"
         [ "librarian_exact"; "verifier_exact" ]
         (List.sort String.compare (Runtime.exact_slot_degradation ()).emptied_lane_ids);
       check
         (list string)
         "the steps it goes past are the ones the catalog refuses to a job that is on"
         [ "runtime.exact_output_lanes.board_attention_exact.steps.1.model"
         ; "runtime.exact_output_lanes.librarian_exact.steps.1.model"
         ]
         (passed_over ());
       check
         int
         "the Models screen has what keeps the job that is off from running"
         3
         (List.length (Runtime.dashboard_runtime_resolved_snapshot ()).rs_order_refusals));
    (* A review by a model without tools and a reader of [wire] are faults of
       the place: the same models go on answering the order. *)
    let alone =
      Printf.sprintf
        {|
[runtime.exact_output_lanes.board_attention_exact]
steps = [{ %s }]

[runtime.exact_output_lanes.verifier_exact]
steps = [{ %s }]

[runtime.media]
vision_reader = { %s }
image_generator = { %s }
|}
        gone
        toolless
        wired
        gone
    in
    write (config [ short; wired ] ^ alone);
    (match Runtime.init_default_degraded_report ~config_path:path with
     | Error error ->
       failf "a place kept the server down: %s" error
     | Ok () ->
       check
         (list string)
         "a job MASC needs and one whose model cannot judge are left empty"
         [ "board_attention_exact"; "verifier_exact" ]
         (List.sort String.compare (Runtime.exact_slot_degradation ()).emptied_lane_ids);
       check
         (list string)
         "each step says why"
         [ "runtime.exact_output_lanes.board_attention_exact.steps.1.model"
         ; "runtime.exact_output_lanes.verifier_exact.steps.1.model"
         ; "runtime.media.image_generator.model"
         ; "runtime.media.vision_reader.model"
         ]
         (passed_over ());
       match Runtime.resolve_assignment "main" with
       | `Lane lane ->
         check
           (list string)
           "the order still calls both"
           [ "codex-one.short"; "wire.short" ]
           (Runtime_lane.ordered_candidates lane)
       | `Missing -> fail "the order is gone");
    match
      Runtime_config_commit.validate_config_text
        ~runtime_config_path:path
        (config ~runtime:"max-context = 200000\n" [ short; wired ] ^ alone)
    with
    | Ok () -> ()
    | Error detail -> failf "a cap waited for the job and the seats: %s" detail)
;;

(* Every writer of the file commits through one check, so a step it held
   against a Keeper's assignment would stop them all. *)
let test_a_save_answers_for_the_faults_it_adds () =
  with_file (fun ~path ~write ->
    let save text = Runtime_config_commit.validate_config_text ~runtime_config_path:path text in
    let saved label text =
      match save text with
      | Ok () -> ()
      | Error detail -> failf "%s: %s" label detail
    in
    let refused label ~names ~not_names text =
      match save text with
      | Ok () -> failf "%s was saved" label
      | Error detail ->
        let says number = String_util.contains_substring detail (step_path number ".model") in
        check bool (label ^ " is named: " ^ detail) true (says names);
        check bool (label ^ " is named alone: " ^ detail) false (says not_names)
    in
    let unheard_of = {|service = "codex", model = "unheard-of"|} in
    write (config [ short ]);
    refused "a step nobody can run" ~names:1 ~not_names:2 (config [ gone; short ]);
    write (config [ gone; short ]);
    saved
      "a cap, beside a step the file has already"
      (config ~runtime:"max-context = 200000\n" [ gone; short ]);
    saved "another place for the step" (config [ short; gone ]);
    saved "the step's repair" (config [ roomy; short ]);
    refused "a second one" ~names:3 ~not_names:1 (config [ gone; short; unheard_of ]);
    let waiting =
      Printf.sprintf "\n[runtime.exact_output_lanes.librarian_exact]\nsteps = [{ %s }]\n" absent
    in
    write (config [ short ] ^ waiting);
    saved
      "a cap, beside a job nobody answered already"
      (config ~runtime:"max-context = 200000\n" [ short ] ^ waiting))
;;

(* A step that did not run where it stands is no news to a save about something
   else. A window somebody states, or an account that is turned on, can be all
   that hid what else is wrong with it. *)
let test_a_step_that_did_not_run_keeps_no_change_out () =
  with_file (fun ~path ~write ->
    let save text = Runtime_config_commit.validate_config_text ~runtime_config_path:path text in
    let saved label ~from text =
      write from;
      match save text with
      | Ok () -> ()
      | Error detail -> failf "%s: %s" label detail
    in
    let refused label ~from ~names text =
      write from;
      match save text with
      | Ok () -> failf "%s was saved" label
      | Error detail ->
        check bool (label ^ " is named: " ^ detail) true
          (String_util.contains_substring detail names)
    in
    let job ?(state = "") name step =
      Printf.sprintf "\n[runtime.exact_output_lanes.%s]\n%ssteps = [{ %s }]\n" name state step
    in
    let fresh = {|service = "own", model = "fresh"|} in
    let window =
      "\n[runtime.services.own.models.fresh]\nmax-context = 65536\ntools-support = true\n"
    in
    let both = config [ short; fresh ] ^ job "librarian_exact" fresh in
    saved "the window of a model that an order calls, and a job that cannot use it" ~from:both
      (both ^ window);
    refused "the same model written into the job"
      ~from:(config [ short; fresh ] ^ window)
      ~names:"runtime.exact_output_lanes.librarian_exact.steps.1.service"
      (both ^ window);
    refused "a window taken from an order that used it"
      ~from:(config [ short; fresh ] ^ window)
      ~names:(step_path 2 ".model")
      (config [ short; fresh ]);
    let other state =
      Printf.sprintf
        {|
[providers.other]
display-name = "Another server"
protocol = "openai-compatible-http"
endpoint = "https://other.invalid/v1"
enabled = %s

[runtime.services.other.models.local]
max-context = 65536
tools-support = true
|}
        state
      ^ job "librarian_exact" ~state:"enabled = false\n" {|service = "other", model = "local"|}
    in
    saved "an account that a job which is off waits for"
      ~from:(config [ roomy ] ^ other "false")
      (config [ roomy ] ^ other "true");
    refused "a step moved to another job"
      ~from:(config [ short ] ^ job "librarian_exact" gone)
      ~names:"runtime.exact_output_lanes.board_attention_exact.steps.1.model"
      (config [ short ] ^ job "board_attention_exact" gone);
    saved "the accounts of the step"
      ~from:(config [ gone ^ {|, accounts = ["subscription"]|}; short ])
      (config [ gone; short ]))
;;

let account ?(lines = "") id protocol endpoint =
  Printf.sprintf "[providers.%s]\nprotocol = %S\nendpoint = %S\n%s\n" id protocol endpoint lines
;;

(* Two accounts of one provider. Only the first is called on a wire that has a
   field for a level. *)
let shared = account "cloud" "openai-compatible-http" "https://cloud.invalid/v1"

let native =
  account
    "cloud-two"
    "ollama-http"
    "https://cloud.invalid"
    ~lines:"catalog-provider = \"cloud\"\n"
;;

let test_a_step_waits_for_the_account_that_takes_its_level () =
  with_file (fun ~path ~write ->
    let high = {|service = "cloud", model = "hosted", effort = "high", accounts = ["cloud"]|} in
    let with_first first = config [ high; local ] ^ first ^ native in
    write (with_first shared);
    match
      Runtime_config_commit.validate_config_text
        ~runtime_config_path:path
        (with_first
           (account
              "cloud"
              "openai-compatible-http"
              "https://cloud.invalid/v1"
              ~lines:"enabled = false\n"))
    with
    | Ok () -> ()
    | Error detail -> failf "its account could not be turned off: %s" detail)
;;

(* An account that is on and of which no call can be made: the catalog has a row
   for it, so a [kind] beside that is refused. A file comes to this without a
   change of its own when a newer catalog brings the row. *)
let miswritten =
  account
    "cloud"
    "openai-compatible-http"
    "https://cloud.invalid/v1"
    ~lines:"kind = \"openai_compat\"\n"
;;

let hosted = {|service = "cloud", model = "hosted"|}
let hosted_by_both = hosted ^ {|, accounts = ["cloud", "cloud-two"]|}

let test_a_server_comes_up_past_an_account_nobody_can_call () =
  with_file (fun ~path ~write ->
    let come_up text =
      write text;
      Runtime.init_default_degraded_report ~config_path:path
    in
    let walks label candidates text =
      match come_up text with
      | Error error -> failf "%s: the server did not come up: %s" label error
      | Ok () ->
        (match Runtime.resolve_assignment "main" with
         | `Lane lane -> check (list string) label candidates (Runtime_lane.ordered_candidates lane)
         | `Missing -> failf "%s: the order is gone" label);
        check
          (list string)
          (label ^ ", and the server can say of which step")
          [ step_path 1 "" ]
          (passed_over ())
    in
    walks "the next step answers" [ "codex-one.short" ] (config [ hosted; short ] ^ miswritten);
    walks
      "the other account of the step answers"
      [ "cloud-two.hosted"; "codex-one.short" ]
      (config [ hosted_by_both; short ] ^ miswritten ^ native);
    match come_up (config [ hosted ] ^ miswritten) with
    | Ok () -> fail "an order with nobody to answer came up"
    | Error error ->
      check bool ("the refusal names the step: " ^ error) true
        (String_util.contains_substring error (step_path 1 ": ")))
;;

(* A job and a seat rest when nobody can call their one account. The order beside
   them goes on. *)
let test_a_job_and_a_seat_rest_with_an_account_nobody_can_call () =
  let takes_jobs = "exact-body-timeout-s = 600.0\n" in
  with_file (fun ~path ~write ->
    write
      (config [ short ]
       ^ account
           "cloud"
           "openai-compatible-http"
           "https://cloud.invalid/v1"
           ~lines:("kind = \"openai_compat\"\n" ^ takes_jobs)
       ^ Printf.sprintf
           {|
[runtime.exact_output_lanes.librarian_exact]
steps = [{ %s }]

[runtime.media]
image_generator = { service = "cloud", model = "drawing" }
|}
           hosted);
    match Runtime.init_default_degraded_report ~config_path:path with
    | Error error -> failf "the server did not come up: %s" error
    | Ok () ->
      check
        (list string)
        "the job rests"
        [ "librarian_exact" ]
        (Runtime.exact_slot_degradation ()).emptied_lane_ids;
      check
        (list string)
        "the server can say of both"
        [ "runtime.exact_output_lanes.librarian_exact.steps.1"
        ; "runtime.media.image_generator"
        ]
        (passed_over ());
      (match Runtime.resolve_assignment "main" with
       | `Lane lane ->
         check
           (list string)
           "the order goes on"
           [ "codex-one.short" ]
           (Runtime_lane.ordered_candidates lane)
       | `Missing -> fail "the order is gone"))
;;

let test_a_save_answers_for_the_accounts_it_calls () =
  with_file (fun ~path ~write ->
    let save ~from text =
      write from;
      Runtime_config_commit.validate_config_text ~runtime_config_path:path text
    in
    let saved label ~from text =
      match save ~from text with
      | Ok () -> ()
      | Error detail -> failf "%s: %s" label detail
    in
    let refused label ~from text =
      match save ~from text with
      | Ok () -> failf "%s was saved" label
      | Error detail ->
        check bool (label ^ " is named: " ^ detail) true
          (String_util.contains_substring detail (step_path 1 ": "))
    in
    let cap = "max-context = 200000\n" in
    saved
      "a cap, beside a step whose account nobody can call"
      ~from:(config [ hosted; short ] ^ miswritten)
      (config ~runtime:cap [ hosted; short ] ^ miswritten);
    saved
      "a cap, beside a step that its other account answers"
      ~from:(config [ hosted_by_both; short ] ^ miswritten ^ native)
      (config ~runtime:cap [ hosted_by_both; short ] ^ miswritten ^ native);
    refused
      "a new step of such an account"
      ~from:(config [ short ] ^ miswritten)
      (config [ hosted; short ] ^ miswritten);
    refused
      "a change that stops an account which answered"
      ~from:(config [ hosted_by_both; short ] ^ shared ^ native)
      (config [ hosted_by_both; short ] ^ miswritten ^ native))
;;

(* A seat calls the first of its accounts that is on, and a job those that take
   jobs. The others answer nothing there, and what is wrong with them stops no
   change. *)
let test_a_place_answers_for_the_accounts_it_calls () =
  let seat accounts =
    Printf.sprintf
      "\n[runtime.media]\n\
       vision_reader = { service = \"cloud\", model = \"seeing\", accounts = [%s] }\n"
      accounts
  in
  with_file (fun ~path ~write ->
    write (config [ short ] ^ miswritten ^ native ^ seat {|"cloud", "cloud-two"|});
    (match Runtime.init_default_degraded_report ~config_path:path with
     | Error error -> failf "a seat kept the server down: %s" error
     | Ok () ->
       (match Runtime.steps_passed_over () with
        | [ Runtime_config_error.Step_refused
              { place = Runtime_schema.Seat Reads_images
              ; fault = Account_unbuildable { account; reason = _ }
              ; index = _
              ; step = _
              }
          ] -> check string "the seat has nobody without it" "cloud" account
        | refusals ->
          failf
            "the seat was taken for one that answers: %s"
            (Runtime_config_error.lines_of_errors
               (List.map Runtime_config_error.error_of_order_refusal refusals))));
    let saved label ~accounts place =
      let on_disk = config [ short ] ^ accounts in
      write on_disk;
      match Runtime_config_commit.validate_config_text ~runtime_config_path:path (on_disk ^ place) with
      | Ok () -> ()
      | Error detail -> failf "%s: %s" label detail
    in
    saved
      "a seat whose first account answers"
      ~accounts:(miswritten ^ native)
      (seat {|"cloud-two", "cloud"|});
    saved
      "a job, beside an account that takes none"
      ~accounts:
        (miswritten
         ^ account
             "cloud-two"
             "ollama-http"
             "https://cloud.invalid"
             ~lines:"catalog-provider = \"cloud\"\nexact-body-timeout-s = 600.0\n"
         ^ "[runtime.services.cloud]\naccounts = [\"cloud-two\", \"cloud\"]\n")
      (Printf.sprintf "\n[runtime.exact_output_lanes.librarian_exact]\nsteps = [{ %s }]\n" hosted))
;;

(* An account at Vertex that goes by a name of its own runs the models the
   catalog lists for Google's API. *)
let vertex =
  account
    "vertex"
    "vertex-gemini"
    "https://us-central1-aiplatform.googleapis.com/v1/projects/fixture-project/locations/us-central1/publishers/google"
;;

let test_a_model_at_vertex_is_one_of_google () =
  let at_vertex = Printf.sprintf {|service = "vertex", model = %S|} in
  check
    (list (pair string int))
    "it takes what the catalog says"
    [ "vertex.starlight", 1048576; "codex-one.short", 272000 ]
    (windows (config [ at_vertex "starlight"; short ] ^ vertex));
  check
    (list string)
    "one the catalog does not list is refused"
    [ step_path 1 ".model" ]
    (refused (config [ at_vertex "unheard-of"; short ] ^ vertex));
  let { Runtime_model_offers.models; unknown_model_efforts = _ } =
    Runtime_model_offers.of_service
      (Llm_provider.Catalog_snapshot.current ())
      (parsed (accounts ^ vertex))
      (Http "vertex")
  in
  check
    (list (pair string (option int)))
    "whoever picks a model is offered it"
    [ "starlight", Some 1048576 ]
    (List.map (fun ({ model; window; _ } : Runtime_model_offers.t) -> model, window) models)
;;

(* The catalog says the window of a model by its other names too, and the
   request asks for the row of the one name it has. *)
let test_a_server_comes_up_past_a_model_by_another_name () =
  with_file (fun ~path ~write ->
    write (config [ {|service = "wire", model = "renowned-latest"|}; short ]);
    match Runtime.init_default_degraded_report ~config_path:path with
    | Error error -> failf "the server did not come up: %s" error
    | Ok () ->
      check
        (list string)
        "the server can say which step it goes past"
        [ step_path 1 ".model" ]
        (passed_over ()))
;;

(* What answered goes on answering, or the save says so. A step beside it that
   nobody answered yet does not take the blame. *)
let test_a_save_stops_nobody_who_answered () =
  with_file (fun ~path ~write ->
    let refused label ~from ~names text =
      write from;
      match Runtime_config_commit.validate_config_text ~runtime_config_path:path text with
      | Ok () -> failf "%s was saved" label
      | Error detail ->
        List.iter
          (fun name ->
             check bool (Printf.sprintf "%s names %s: %s" label name detail) true
               (String_util.contains_substring detail name))
          names
    in
    let one_account_then_the_rest = [ roomy ^ {|, accounts = ["subscription"]|}; roomy; local ] in
    refused "a window the first step cannot use"
      ~from:(config one_account_then_the_rest)
      ~names:[ step_path 1 "" ]
      (config ~head:"max-context = 65536\n" one_account_then_the_rest);
    refused "the same window, with the step that did not have to answer"
      ~from:(config one_account_then_the_rest)
      ~names:[ step_path 1 "" ]
      (config ~head:"max-context = 65536\n" [ roomy; local ]);
    let unknown = {|service = "claude-code", model = "unheard-of"|} in
    refused "a step mended in one order and broken in another"
      ~from:(config [ unknown; local ])
      ~names:[ "runtime.orders.narrow.steps.1" ]
      (config [ unknown; local ]
       ^ Printf.sprintf
           {|
[runtime.orders.narrow]
max-context = 65536
steps = [{ %s }, { %s }]

[runtime.services.claude-code.models.unheard-of]
max-context = 1000000
|}
           unknown
           local);
    let review ?(state = "") steps =
      Printf.sprintf
        "\n[runtime.exact_output_lanes.verifier_exact]\n%ssteps = [%s]\n"
        state
        (String.concat ", " (List.map (Printf.sprintf "{ %s }") steps))
    in
    let without name =
      let table = Printf.sprintf "[providers.%s]\n" name in
      String_util.replace_substring ~needle:table ~by:(table ^ "enabled = false\n")
    in
    let reviewed = config [ wired ] ^ review [ roomy; toolless ] in
    refused "a review that goes from the one who judges to the one who cannot"
      ~from:reviewed
      ~names:
        [ "turn on one of claude-code\n"
        ; "runtime.exact_output_lanes.verifier_exact.steps.2.model"
        ]
      (without "subscription" reviewed);
    refused "a review turned on with nobody who judges"
      ~from:(config [ wired ] ^ review ~state:"enabled = false\n" [ toolless ])
      ~names:[ "runtime.exact_output_lanes.verifier_exact.steps.1.model" ]
      (config [ wired ] ^ review [ toolless ]);
    let twice = [ toolless ^ {|, accounts = ["wire"]|}; toolless ] in
    write (config [ wired ] ^ review ~state:"enabled = false\n" twice);
    match
      Runtime_config_commit.validate_config_text ~runtime_config_path:path (config [ wired ] ^ review twice)
    with
    | Ok () -> fail "a review was turned on with a model that cannot judge in both its steps"
    | Error detail ->
      check bool ("no account that is on is asked for: " ^ detail) false
        (String_util.contains_substring detail "turn on one of"))
;;

(* The shipped catalog, not the one above: what a client offers in the model
   list has to load when it is chosen. *)
let test_a_model_a_client_offers_is_a_step () =
  let module Client = Runtime_client_models in
  let shipped = Llm_provider.Catalog_snapshot.current () in
  let step service (model : Client.model) =
    Printf.sprintf
      "service = %S, model = %S%s"
      service
      model.api_name
      (Option.fold
         ~none:""
         ~some:(fun effort ->
           Printf.sprintf ", effort = %S" (Llm_provider.Reasoning_effort.to_string effort))
         model.reasoning_effort)
  in
  List.iter
    (fun (client, service) ->
       match Client.models_for_snapshot client shipped with
       | Error detail -> fail detail
       | Ok [] -> failf "%s offers no model" service
       | Ok (_ :: _ as models) ->
         check
           int
           (service ^ ": one runtime for each model it offers")
           (List.length models)
           (List.length (windows (config (List.map (step service) models)))))
    [ Client.Claude_code, "claude-code"; Client.Codex, "codex" ]
;;

let taken text service model =
  Runtime_model_thinking.at_service
    (Llm_provider.Catalog_snapshot.current ())
    (parsed text)
    (Http service)
    ~model
;;

let names_of : Runtime_model_thinking.levels -> string list option = function
  | Takes levels -> Some (List.map Llm_provider.Reasoning_effort.to_string levels)
  | Unsaid -> None
  | Unasked reason -> failf "no account could be asked: %s" reason
;;

let takes text service model =
  let { Runtime_model_thinking.efforts; switch } = taken text service model in
  names_of efforts, switch
;;

(* One model takes what the account sends for it: a provider can answer on two
   wires, and only one of them has a field for a level. *)
let test_a_model_takes_what_its_account_sends () =
  let of_preset preset =
    let capabilities = Llm_provider.Capability_profile.capabilities_of_preset preset in
    names_of (Runtime_model_thinking.levels_of_list capabilities.accepted_reasoning_efforts)
  in
  let router = account "router" "openai-compatible-http" "https://router.invalid/v1" in
  let plan = account "plan" "openai-compatible-http" "https://plan.invalid/v4" in
  let own facts =
    accounts
    ^ "\n[runtime.services.own.models.stated]\nmax-context = 65536\ntools-support = true\n"
    ^ facts
  in
  List.iter
    (fun (label, text, service, model, expected) ->
       check (pair (option (list string)) bool) label expected (takes text service model))
    [ ( "what the provider says of the wire"
      , shared
      , "cloud"
      , "hosted"
      , (of_preset Ollama_cloud_v1, false) )
    ; "the same model over the provider's own API", native, "cloud", "hosted", (Some [], true)
    ; "a step that may come to either", shared ^ native, "cloud", "hosted", (Some [], false)
    ; ( "a model without a row, where there is no field for a level"
      , native
      , "cloud"
      , "unlisted"
      , (Some [], true) )
    ; ( "a model without a row, at a provider that answers for all of them"
      , router
      , "router"
      , "any/model"
      , (of_preset Openrouter, false) )
    ; "a row that turns on and off", plan, "plan", "switched", (Some [], true)
    ; "a row that always thinks", plan, "plan", "always-on", (Some [], false)
    ; "a row that thinks and lists no level", accounts, "wire", "unranked", (None, false)
    ; ( "a row that does not think, on a wire with levels for all of them"
      , shared
      , "cloud"
      , "unthinking"
      , (Some [], false) )
    ; "a server of one's own", accounts, "own", "local", (None, false)
    ; "a model that is said not to think", own "thinking-support = false\n", "own", "stated", (Some [], false)
    ; ( "a model that is said to turn on and off"
      , own
          "thinking-support = true\n[runtime.services.own.models.stated.capabilities]\n\
           thinking-control-format = \"chat-template-kwargs\"\n"
      , "own"
      , "stated"
      , (Some [], true) )
    ]
;;

(* The catalog says what its providers speak, and an account that says so again
   has no request. That is a fault of the account, not a word about the model:
   the accounts beside it decide, and where there are none a save says why. *)
let test_an_account_without_a_request_has_no_say () =
  let restated ~lines =
    account
      "cloud"
      "openai-compatible-http"
      "https://cloud.invalid/v1"
      ~lines:("kind = \"openai_compat\"\n" ^ lines)
  in
  let of_the_catalog ~lines id protocol endpoint =
    account id protocol endpoint ~lines:("catalog-provider = \"cloud\"\n" ^ lines)
  in
  let levelled ~lines =
    of_the_catalog ~lines "cloud-two" "openai-compatible-http" "https://cloud.invalid/v1"
  in
  let native ~lines = of_the_catalog ~lines "cloud-two" "ollama-http" "https://cloud.invalid" in
  let answer = pair (option (list string)) bool in
  List.iter
    (fun (label, beside) ->
       let alone = takes (accounts ^ beside ~lines:"") "cloud" "hosted" in
       check
         answer
         (label ^ " decides")
         alone
         (takes (accounts ^ restated ~lines:"" ^ beside ~lines:"") "cloud" "hosted"))
    [ "an account with levels", levelled; "an account with a switch", native ];
  let off = "enabled = false\n" in
  let high = {|service = "cloud", model = "hosted", effort = "high"|} in
  let is_refused beside =
    faults (config [ high; local ] ^ restated ~lines:off ^ beside)
    |> List.mem (step_path 1 ".effort")
  in
  check
    (list bool)
    "a step nobody answers yet is held to what the other account takes"
    [ false; true ]
    (List.map is_refused [ levelled ~lines:off; native ~lines:off ]);
  match (taken (accounts ^ restated ~lines:"") "cloud" "hosted").efforts with
  | Takes _ | Unsaid -> fail "an account without a request was asked"
  | Unasked reason as efforts ->
    check bool "there is no level to pick" true (Runtime_model_thinking.offered efforts = Some []);
    with_file (fun ~path ~write ->
      let on_disk = config [ local ] ^ restated ~lines:off in
      write on_disk;
      let saved step =
        Runtime_config_commit.validate_config_text
          ~runtime_config_path:path
          (config [ step; local ] ^ restated ~lines:off)
      in
      check (result unit string) "a step without a level waits for its account" (Ok ())
        (saved {|service = "cloud", model = "hosted"|});
      match saved high with
      | Ok () -> fail "a level was saved that no request can carry"
      | Error detail ->
        check bool ("the refusal says why: " ^ detail) true
          (String_util.contains_substring detail reason))
;;

(* Whoever picks the first model has to say its window. The second takes no
   turn, and a catalog says no window of such a model either. *)
let test_a_model_without_a_window_is_offered () =
  let { Runtime_model_offers.models; unknown_model_efforts = _ } =
    Runtime_model_offers.of_service
      (Llm_provider.Catalog_snapshot.current ())
      (parsed accounts)
      (Http "wire")
  in
  check
    (list (pair string (option (list string))))
    "the one that takes turns, with its levels"
    [ "unmeasured", Some [] ]
    (List.filter_map
       (fun ({ model; window; efforts; _ } : Runtime_model_offers.t) ->
          if Option.is_none window then Some (model, names_of efforts) else None)
       models)
;;

let rec says word : Yojson.Safe.t -> bool = function
  | `String said -> String.equal said word
  | `Assoc fields -> List.exists (fun (_, value) -> says word value) fields
  | `List values -> List.exists (says word) values
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ -> false
;;

(* What the row of a model and the bodies of its requests come to: the levels
   listed that go out. [None] where the model thinks and lists none, and all of
   them would go out if it did. *)
let levels_that_go_out (request : Llm_provider.Provider_config.t) =
  let module Effort = Llm_provider.Reasoning_effort in
  let capabilities, (_ : Llm_provider.Provider_config.capability_source) =
    Llm_provider.Provider_config.resolve_request_capabilities request
  in
  let goes_out level =
    let enable_thinking, reasoning_effort =
      if Effort.equal level None_ then (Some false, None) else (None, Some level)
    in
    let config =
      { request with
        Llm_provider.Provider_config.enable_thinking
      ; reasoning_effort
      ; model_capabilities_override =
          Some { capabilities with accepted_reasoning_efforts = Some Effort.all }
      }
    in
    match
      Llm_provider.Complete_common.serialize_http_request_body
        ~config
        ~messages:[]
        ~tools:[]
    with
    | Ok body -> says (Effort.to_string level) (Yojson.Safe.from_string body)
    | Error (_ : Llm_provider.Http_error.http_error) -> false
  in
  let is_none level = Effort.equal level None_ in
  match capabilities.supports_reasoning, capabilities.accepted_reasoning_efforts with
  | false, (Some _ | None) -> Some []
  | true, Some listed ->
    Some
      (List.filter
         (fun level -> List.exists (Effort.equal level) listed && goes_out level)
         Effort.all)
  | true, None ->
    if List.for_all (fun level -> is_none level || goes_out level) Effort.all
    then None
    else Some []
;;

(* The shipped catalog again, and an account of every service that can be
   connected over its API. [none] stands apart: it turns thinking off, and a
   model that lists no such level can have a switch for it. *)
let test_a_model_takes_the_levels_it_is_offered_with () =
  let module Effort = Llm_provider.Reasoning_effort in
  let shipped = Llm_provider.Catalog_snapshot.current () in
  let account_of (row : Runtime_model_services.t) =
    let entry : Runtime_new_account.entry =
      match row.way with
      | Key _ -> Key_variable "MASC_TEST_A_KEY_NOBODY_SET"
      | Login | Open -> Unstated
    in
    match Runtime_new_account.of_service (parsed accounts) row ~label:None entry with
    | Ok account -> Runtime_new_account.table account
    | Error detail -> failf "no account of %s: %s" row.label detail
  in
  let request_of service account model =
    match load (config [ Printf.sprintf "service = %S, model = %S" service model ] ^ account) with
    | Ok [ { execution = Runtime_execution.Agent_core sealed; _ } ] ->
      Runtime_account_access.api_declaration sealed
    | Ok _ -> failf "%s at %s is not one runtime that is called over its API" model service
    | Error failure -> failf "%s at %s: %s" model service (describe failure)
  in
  let agree service account ({ model; window; efforts; thinking_switch; _ } : Runtime_model_offers.t) =
    (* A window that the catalog does not say comes with the step. *)
    let account =
      match window with
      | Some (_ : int) -> account
      | None ->
        Printf.sprintf
          "%s\n[runtime.services.%s.models.%S]\nmax-context = 65536\ntools-support = true\n"
          account
          service
          model
    in
    let going_out = levels_that_go_out (request_of service account model) in
    check
      (option (list string))
      (Printf.sprintf "%s at %s is offered with what goes out" model service)
      (names_of (Runtime_model_thinking.levels_of_list going_out))
      (names_of efforts);
    let step = Printf.sprintf "service = %S, model = %S, %s" service model in
    let levels =
      List.map (fun level -> step (Printf.sprintf "effort = %S" (Effort.to_string level))) Effort.all
    in
    let switches = List.map step [ "thinking = true"; "thinking = false" ] in
    let faults = faults (config (levels @ switches) ^ account) in
    let is_taken key index = not (List.mem (step_path (index + 1) key) faults) in
    let offered = Option.value going_out ~default:[] in
    List.iteri
      (fun index level ->
         let is_offered = List.exists (Effort.equal level) offered in
         let label = Printf.sprintf "%s at %s takes %s" model service (Effort.to_string level) in
         if is_offered || not (Effort.equal level None_)
         then check bool label is_offered (is_taken ".effort" index))
      Effort.all;
    if thinking_switch
    then
      List.iteri
        (fun index _ ->
           check
             bool
             (Printf.sprintf "%s at %s turns on and off" model service)
             true
             (is_taken ".thinking" (List.length levels + index)))
        switches
  in
  List.iter
    (fun (row : Runtime_model_services.t) ->
       match row.service with
       | Claude_code | Codex | Acp _ -> ()
       | Http service ->
         let account = account_of row in
         let config = parsed (accounts ^ account) in
         let { Runtime_model_offers.models; unknown_model_efforts = _ } =
           Runtime_model_offers.of_service shipped config row.service
         in
         check bool (service ^ " has models to offer") false (List.is_empty models);
         List.iter (agree service account) models)
    (Runtime_model_services.shipped ()).services
;;

let () =
  let case name test = test_case name `Quick (with_catalog test) in
  run
    "runtime_order_admission"
    [ ( "steps against the catalog"
      , [ case "each service has its own window" test_each_service_has_its_own_window
        ; case "a fault names its step" test_a_fault_names_its_step
        ; case "a fault names its job or seat" test_a_fault_names_its_job_or_seat
        ; case
            "a place needs a model that does its work"
            test_a_place_needs_a_model_that_does_its_work
        ; case "a job that is on needs an account" test_a_job_that_is_on_needs_an_account
        ; case "a job starts a client within its seats" test_a_job_starts_a_client_within_its_seats
        ; case "a step is judged before its account comes" test_a_step_is_judged_before_its_account_comes
        ; case "thinking the request cannot carry" test_thinking_the_request_cannot_carry
        ; case
            "a model takes what its account sends"
            test_a_model_takes_what_its_account_sends
        ; case
            "an account without a request has no say"
            test_an_account_without_a_request_has_no_say
        ; case "Claude Code has levels of its own" test_claude_code_has_levels_of_its_own
        ; case "an ACP step waits for its session" test_an_acp_step_waits_for_its_session
        ; case "a window the client does not take" test_a_window_the_client_does_not_take
        ; case "a service table nobody reads" test_a_service_table_nobody_reads
        ; case "the health of a table nobody reads" test_the_health_of_a_table_nobody_reads
        ; case "a model without a window is offered" test_a_model_without_a_window_is_offered
        ; case "a server comes up past a refused step" test_a_server_comes_up_past_a_refused_step
        ; case
            "a probe comes up where the server does"
            test_a_probe_comes_up_where_the_server_does
        ; case "a server comes up without a job" test_a_server_comes_up_without_a_job
        ; case "a save answers for the faults it adds" test_a_save_answers_for_the_faults_it_adds
        ; case
            "a step waits for the account that takes its level"
            test_a_step_waits_for_the_account_that_takes_its_level
        ; case "a model at Vertex is one of Google" test_a_model_at_vertex_is_one_of_google
        ; case
            "a server comes up past a model by another name"
            test_a_server_comes_up_past_a_model_by_another_name
        ; case
            "a server comes up past an account nobody can call"
            test_a_server_comes_up_past_an_account_nobody_can_call
        ; case
            "a job and a seat rest with an account nobody can call"
            test_a_job_and_a_seat_rest_with_an_account_nobody_can_call
        ; case
            "a save answers for the accounts it calls"
            test_a_save_answers_for_the_accounts_it_calls
        ; case
            "a place answers for the accounts it calls"
            test_a_place_answers_for_the_accounts_it_calls
        ; case
            "a step that did not run keeps no change out"
            test_a_step_that_did_not_run_keeps_no_change_out
        ; case "a save stops nobody who answered" test_a_save_stops_nobody_who_answered
        ; test_case
            "a model a client offers is a step"
            `Quick
            test_a_model_a_client_offers_is_a_step
        ; test_case
            "a model takes the levels it is offered with"
            `Quick
            test_a_model_takes_the_levels_it_is_offered_with
        ] )
    ]
;;
