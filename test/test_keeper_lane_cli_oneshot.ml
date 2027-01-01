open Alcotest

(* The cli-slot executor mirrors the HTTP lane contract on a transport with no
   request body: the prompt must end with the exact Agent Core schema sentence
   (both transports instruct with the same words), and the answer is parsed
   with strict [Yojson.Safe.from_string] — a fenced answer is invalid output,
   not something to repair. The walk advances per slot and keeps every
   failure in order.

   The runtime fixture is the panel one: a stub HTTP binding and a
   claude-code binding whose CLI is /usr/bin/true, enough to classify ids
   without executing a client. Each official-client account declares
   [max-concurrent], as an account in an exact lane must, so a walk over
   {!Masc.Exact_lane_slots} takes a seat and runs the client. *)

module Exact_output = Agent_core.Exact_output
module Cli_oneshot = Masc.Keeper_lane_cli_oneshot
module Slots = Masc.Exact_lane_slots
module Walk = Masc.Exact_lane_walk
module Lane = Standalone_lane

let fixture ?(claude_cli = "/usr/bin/true") () =
  Printf.sprintf {|
[runtime]
default = "main"

[runtime.orders.main]
steps = [
  { service = "stub-http", model = "gpt-5.4" },
  { service = "claude-code", model = "claude-sonnet-5" },
]

[providers.stub-http]
display-name = "Stub HTTP"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"

[providers.claude_code]
display-name = "Claude Code Max Subscription"
protocol = "claude-code"
command = %S
max-concurrent = 1

[runtime.services.stub-http.models."gpt-5.4"]
max-context = 200000
tools-support = true

[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 1000000
|} claude_cli
;;

let official_client_runtime = "claude_code.claude-sonnet-5"
let agent_core_runtime = "stub-http.gpt-5.4"

let write_file ~path ~perm contents =
  let channel = open_out_gen [ Open_creat; Open_trunc; Open_wronly ] perm path in
  Fun.protect
    ~finally:(fun () -> close_out channel)
    (fun () -> output_string channel contents)
;;

let with_runtime f =
  let path = Filename.temp_file "lane-cli-oneshot" ".toml" in
  Fun.protect
    ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ())
    (fun () ->
       write_file ~path ~perm:0o600 (fixture ());
       match Runtime.init_default ~config_path:path with
       | Error detail -> failf "fixture runtime must initialize: %s" detail
       | Ok () -> f ())
;;

let requirement =
  Exact_output.make_output_requirement
    ~schema:
      (`Assoc
          [ "type", `String "object"
          ; "properties", `Assoc [ "verdict", `Assoc [ "type", `String "string" ] ]
          ; "required", `List [ `String "verdict" ]
          ])
    ~minimum_guarantee:Exact_output.Json_syntax
;;

let run ?runner ~runtime_id () =
  Cli_oneshot.run
    ?runner
    ~base_dir:"/tmp"
    ~runtime_id
    ~system_prompt:"You judge."
    ~requirement
    ~prompt:"Judge this."
    ()
;;

let unreachable_runner ~runtime:{Runtime_instance.id=runtime_id;_} ~system_prompt:_ ~output_schema:_ ~prompt:_ =
  failf "the runner must not run for %s" runtime_id
;;

(* [runtime_ids] as the CLI slots of one exact lane, walked by
   {!Masc.Exact_lane_slots.walk} with every parsed answer accepted. Each slot
   the walk passed is read back as the one-shot's own failure, in walk
   order: a held slot as [Held], a failed visit as the client's failure.
   The fixtures' accounts publish seats and no answer is rejected, so a slot
   passed any other way fails the test. *)
let walk_slots ?runner ?codex_tools ?(caller = Lane.Keeper_work) ?on_wait ~env ~base_dir runtime_ids =
  let proceed _ : (unit, string) result = Ok () in
  let as_failure = function
    | Walk.Held { slot; until } -> Cli_oneshot.Held { runtime_id = Slots.id slot; until }
    | Walk.Failed { slot = _; failure = Slots.Cli_failed { runtime_id = _; failure } } -> failure
    | Walk.Failed
        { slot
        ; failure =
            ( Slots.Http_failed _ | Slots.Cli_rejected _ | Slots.Cli_unfit _
            | Slots.Cli_seats_unpublished _ | Slots.Http_unfit _ )
        } -> failf "%s was passed without a client failure" (Slots.id slot)
  in
  let as_passed_failure = function
    | Walk.Ruled_out slot -> as_failure slot
    | Walk.Seats_full slot -> failf "%s was passed for its seats" (Slots.id slot)
  in
  match
    Slots.walk ?runner ?codex_tools ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env) ~base_dir
      ~caller ?on_wait ~messages:[] ~requirement
      ~cli_request:(Some { Slots.system_prompt = ""; prompt = "Judge this." })
      ~before_measurement_dispatch:proceed ~on_measurement_terminal:proceed
      ~before_dispatch:proceed
      ~validate_http:(fun (_ : Exact_output.flow_success) ->
        Exact_output.Reject_and_advance "the lane declares no HTTP slot")
      ~validate_cli:(fun json -> Ok json)
      ~before_cli_visit:(fun ~runtime_id:_ -> Ok ())
      ~on_failed:(fun ~failed:_ -> Ok ())
      ~on_advance:(fun ~failed:_ ~next:_ -> Ok ())
      (List.map
         (fun runtime_id ->
            Slots.Cli_slot { runtime_id; runtime = Runtime.get_runtime_by_id runtime_id })
         runtime_ids)
  with
  | Walk.Answered { slot = _; value = Slots.Cli_answered { runtime_id; accepted }; passed } ->
    Some (runtime_id, accepted), List.map as_passed_failure passed
  | Walk.Answered { slot; value = Slots.Http_answered _; passed = _ } ->
    failf "%s answered as an HTTP slot" (Slots.id slot)
  | Walk.Exhausted { passed; standing = _ } -> None, List.map as_failure passed
  | Walk.Stopped { slot; stop = _; passed = _ } -> failf "the walk stopped at %s" (Slots.id slot)
;;

(* The answer, or every slot's failure when none answered. *)
let walk ?runner ~env ~base_dir runtime_ids =
  match walk_slots ?runner ~env ~base_dir runtime_ids with
  | Some answer, (_ : Cli_oneshot.failure list) -> Ok answer
  | None, failures -> Error failures
;;

(* Reproduce a burst on one official account. Keep the client and slot
   identical between runs. Only the producer of the final ask changes.
   Count actual invocations ahead of it, independently of wall time. *)
let test_background_lane_turns () =
  with_runtime (fun () ->
    Eio_main.run @@ fun env ->
    let module Scheduler = Llm_provider.Slot_scheduler in
    let seats =
      match Option.bind (Runtime.get_runtime_by_id official_client_runtime) Slots.account_scheduler with
      | None -> fail "expected the client's published account"
      | Some seats -> seats
    in
    let burst = List.init 53 Fun.id in
    let last = List.length burst in
    let run caller =
      let served = ref [] in
      let enqueue sw caller id =
        let waiting, ready = Eio.Promise.create () in
        let on_wait _ = Eio.Promise.resolve ready () in
        let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
          served := id :: !served;
          Ok {|{"verdict":"accepted"}|}
        in
        Eio.Fiber.fork ~sw (fun () ->
          match walk_slots ~runner ~caller ~on_wait ~env ~base_dir:"." [ official_client_runtime ] with
          | Some _, [] ->
            if not (Eio.Promise.is_resolved waiting) then fail "the held seat was bypassed"
          | Some _, _ :: _ | None, _ -> fail "the queued client should answer");
        Eio.Promise.await waiting
      in
      Eio.Switch.run (fun sw ->
        Scheduler.with_permit ~admission_class:Standard seats (fun () ->
          List.iter (enqueue sw (Lane.Standalone Librarian_memory)) burst;
          enqueue sw caller last;
          let at_start = Scheduler.wait_snapshot ~queue_class:Background seats in
          check int "every request counts in the same class" (last + 1) at_start.same_class;
          enqueue sw Lane.Keeper_work (-1)));
      let usage = Scheduler.snapshot seats in
      check (pair int int) "no waiter or client left" (0, 0) (usage.queue_length, usage.active);
      match List.rev !served with
      | -1 :: background -> background
      | _ -> fail "foreground must still go first"
    in
    let fifo = run (Lane.Standalone Librarian_memory) in
    let shared = run (Lane.Standalone Workspace_memory_curator) in
    check (list int) "one producer is FIFO" (burst @ [last]) fifo;
    check (list int) "first memory turn, then curator, then remaining memory in order"
      (List.take 1 burst @ [last] @ List.drop 1 burst) shared)
;;

let test_non_official_ids_are_refused_before_the_runner () =
  with_runtime (fun () ->
    (* An id no runtime.toml binding declares at all: [Runtime.get_runtime_by_id]
       answers [None], so this is a distinct, correctly-labeled case from a
       binding that resolves but is not an official client (below). Before
       runtime.ml validated every exact-output lane slot at load
       (#38983-class defect), both cases answered the same
       "is not an official-client runtime" message, which sent an operator
       chasing a client-configuration problem that was actually a typo. *)
    (match run ~runner:unreachable_runner ~runtime_id:"nope.not-configured" () with
     | Error (Cli_oneshot.Unknown_runtime { runtime_id }) ->
       check string "unknown id is named" "nope.not-configured" runtime_id
     | Ok _ | Error _ -> fail "an unknown id must be refused as unconfigured");
    match run ~runner:unreachable_runner ~runtime_id:agent_core_runtime () with
    | Error (Cli_oneshot.Not_an_official_client { runtime_id }) ->
      check string "http binding is named" agent_core_runtime runtime_id
    | Ok _ | Error _ -> fail "an HTTP binding must be refused as non-official")
;;

(* A lane whose only CLI slot waits for a reset its provider stated starts no
   client. Before the rule the walk called that slot on every run until the
   reset (85 calls in 86 minutes on 2026-11-09). [unreachable_runner] fails the
   test if called. *)
let test_a_held_only_slot_calls_no_runner () =
  with_runtime (fun () ->
    Eio_main.run @@ fun env ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let runtime =
        match Runtime.get_runtime_by_id official_client_runtime with
        | Some runtime -> runtime
        | None -> fail "the official-client fixture runtime must exist"
      in
      let resets_at = Time_compat.now () +. 3600.0 in
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Runtime_instance.quota_scope_of_runtime runtime) ~resets_at;
      match
        walk ~runner:unreachable_runner ~env ~base_dir:"/tmp" [ official_client_runtime ]
      with
      | Error [ (Cli_oneshot.Held { runtime_id; until } as held) ] ->
        check string "the held slot is named" official_client_runtime runtime_id;
        check (float 0.0) "it waits for the reset the provider stated" resets_at until;
        check bool "a held slot reads as the account's rest" true
          (Cli_oneshot.refused_for_binding_rest held)
      | Ok _ | Error _ -> fail "a lane whose only slot is held must end held, uncalled"))
;;

let test_prompt_carries_the_exact_agent_core_schema_sentence () =
  with_runtime (fun () ->
    let seen_prompt = ref None in
    let runner ~runtime:_ ~system_prompt ~output_schema:_ ~prompt =
      check string "system prompt passes through" "You judge." system_prompt;
      seen_prompt := Some prompt;
      Ok {|{"verdict":"pass"}|}
    in
    match run ~runner ~runtime_id:official_client_runtime () with
    | Error failure -> failf "must succeed: %s" (Cli_oneshot.failure_to_string failure)
    | Ok value ->
      check string "answer is the parsed JSON" {|{"verdict":"pass"}|}
        (Yojson.Safe.to_string value);
      (match !seen_prompt with
       | None -> fail "the runner never saw a prompt"
       | Some prompt ->
         let instruction = Exact_output.schema_instruction_text requirement in
         let suffix_matches =
           String.length prompt >= String.length instruction
           && String.equal
                (String.sub
                   prompt
                   (String.length prompt - String.length instruction)
                   (String.length instruction))
                instruction
         in
         check bool "prompt ends with the Agent Core instruction" true suffix_matches))
;;

(* A schema with only supported fields reaches the native channel unchanged. *)
let test_the_runner_receives_the_callers_own_schema () =
  with_runtime (fun () ->
    let seen_schema = ref None in
    let runner ~runtime:_ ~system_prompt:_ ~output_schema ~prompt:_ =
      seen_schema := Some output_schema;
      Ok {|{"verdict":"pass"}|}
    in
    match run ~runner ~runtime_id:official_client_runtime () with
    | Error failure -> failf "must succeed: %s" (Cli_oneshot.failure_to_string failure)
    | Ok _ ->
      (match !seen_schema with
       | None -> fail "the runner never saw a schema"
       | Some schema ->
         check
           string
           "the schema is the requirement's own, byte for byte"
           (Yojson.Safe.to_string (Exact_output.domain_schema requirement))
           (Yojson.Safe.to_string schema)))
;;

(* Both channels, not one instead of the other: the flag refuses what does not
   match, the sentence says what to write. llama.cpp documents that a schema
   handed to a grammar is never shown to the model, and the two CLIs re-prompt
   on a mismatch -- a model that was told the shape needs fewer rounds. *)
let test_the_prompt_keeps_its_instruction_alongside_the_schema () =
  with_runtime (fun () ->
    let both = ref None in
    let runner ~runtime:_ ~system_prompt:_ ~output_schema ~prompt =
      both := Some (output_schema, prompt);
      Ok {|{"verdict":"pass"}|}
    in
    match run ~runner ~runtime_id:official_client_runtime () with
    | Error failure -> failf "must succeed: %s" (Cli_oneshot.failure_to_string failure)
    | Ok _ ->
      (match !both with
       | None -> fail "the runner never ran"
       | Some (schema, prompt) ->
         check bool "the schema channel is populated" true (schema <> `Null);
         let instruction = Exact_output.schema_instruction_text requirement in
         check
           bool
           "and the prompt still carries the instruction"
           true
           (String.length prompt >= String.length instruction)))
;;

let test_a_fenced_answer_is_invalid_output_not_repaired () =
  with_runtime (fun () ->
    let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
      Ok "```json\n{\"verdict\":\"pass\"}\n```"
    in
    match run ~runner ~runtime_id:official_client_runtime () with
    | Error (Cli_oneshot.Invalid_json_output { runtime_id; _ }) ->
      check string "the failing slot is named" official_client_runtime runtime_id
    | Ok _ -> fail "a fenced answer must not parse"
    | Error failure ->
      failf "wrong failure class: %s" (Cli_oneshot.failure_to_string failure))
;;

let test_observer_retains_rejected_raw_output () =
  with_runtime (fun () ->
    List.iter (fun text ->
      let seen = ref [] in
      let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ = Ok text in
      let (_ : (Yojson.Safe.t, Cli_oneshot.failure) result) =
        Cli_oneshot.run ~runner ~observe:(fun event -> seen := event :: !seen)
          ~base_dir:"/tmp" ~runtime_id:official_client_runtime ~system_prompt:"" ~requirement
          ~prompt:"Judge this." ()
      in
      match List.rev !seen with
      | [Cli_oneshot.Dispatching dispatch; Cli_oneshot.Raw_response response] ->
        check string "only admitted runtime dispatched" official_client_runtime dispatch.runtime_id;
        check string "response names its own runtime" official_client_runtime response.runtime_id;
        check string "raw output survives both syntax and semantic rejection" text response.text
      | _ -> fail "dispatch and raw response observations missing")
      ["not JSON"; {|{"verdict":"unrelated"}|}])
;;

let test_walk_advances_and_keeps_every_failure_in_order () =
  with_runtime (fun () ->
    let runner ~runtime:{Runtime_instance.id=runtime_id;_} ~system_prompt:_ ~output_schema:_ ~prompt:_ =
      if String.equal runtime_id official_client_runtime
      then Ok {|{"verdict":"pass"}|}
      else Error (Masc.Official_client_oneshot.Setup_failure "spawn failed")
    in
    (* Both ids classify as official clients only when configured; the walk
       still records the refusal of the unknown one and advances. *)
    Eio_main.run @@ fun env ->
    match
      walk_slots ~runner ~env ~base_dir:"/tmp" [ "nope.not-configured"; official_client_runtime ]
    with
    | None, failures ->
      failf
        "the walk must land on the second slot: %s"
        (String.concat "; " (List.map Cli_oneshot.failure_to_string failures))
    | Some (runtime_id, value), observed ->
      (match observed with
       | [Cli_oneshot.Unknown_runtime { runtime_id = rejected_id }] ->
         check string "prior rejection is observed before success" "nope.not-configured" rejected_id
       | _ -> fail "success must retain one prior refusal observation");
      check string "second slot answered" official_client_runtime runtime_id;
      check string "value parsed" {|{"verdict":"pass"}|} (Yojson.Safe.to_string value))
;;

let test_walk_exhaustion_returns_every_failure () =
  with_runtime (fun () ->
    let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ = Error (Masc.Official_client_oneshot.Setup_failure "quota") in
    Eio_main.run @@ fun env ->
    match walk ~runner ~env ~base_dir:"/tmp" [ official_client_runtime; "nope.not-configured" ] with
    | Ok _ -> fail "every slot must fail"
    | Error [ first; second ] ->
      (match first, second with
       | ( Cli_oneshot.Execution_failed { runtime_id = first_id; cause }
         , Cli_oneshot.Unknown_runtime { runtime_id = second_id } ) ->
         check string "first failure is the runner's" official_client_runtime first_id;
         check bool "runner cause is kept" true
           (cause = Masc.Official_client_oneshot.Setup_failure "quota");
         check string "second failure is the refusal" "nope.not-configured" second_id
       | _ -> fail "failures must keep walk order and class")
    | Error failures -> failf "expected two failures, got %d" (List.length failures))
;;

let test_an_empty_walk_is_an_empty_error () =
  with_runtime (fun () ->
    Eio_main.run @@ fun env ->
    match walk ~runner:unreachable_runner ~env ~base_dir:"/tmp" [] with
    | Error [] -> ()
    | Ok _ | Error _ -> fail "no declared slots means an empty exhaustion")
;;

(* These fixtures drive the actual Claude stream adapter, the Codex
   app-server client and the ACP client through the default runner. A string-only runner cannot
   prove that a typed provider rejection reaches the shared quota table. *)
let shell_quote text =
  "'" ^ String.concat "'\"'\"'" (String.split_on_char '\'' text) ^ "'"
;;

let a1 = official_client_runtime
let a2 = "claude_code.claude-opus-5-5"
let b = "agy.gemini-fixture"
let c = "codex.gpt-fixture"

let quota_fixture ~claude_cli ~agy_cli ~codex_cli ~oauth_source =
  let base = fixture ~claude_cli () in
  base ^ Printf.sprintf {|
[runtime.orders.quota]
steps = [
  { service = "claude-code", model = "claude-opus-5-5" },
  { service = "antigravity", model = "gemini-fixture" },
  { service = "codex", model = "gpt-fixture" },
]
[providers.agy]
protocol = "acp"
driver = "antigravity"
command = %S
args = ["acp"]
credentials = { type = "file", path = %S }
max-concurrent = 1
[providers.codex]
protocol = "codex-app-server"
command = %S
max-concurrent = 1
[runtime.services.claude-code.models.claude-opus-5-5]
max-context = 1000000
[runtime.services.antigravity.models.gemini-fixture]
max-context = 128000
[runtime.services.codex.models.gpt-fixture]
max-context = 400000
|} agy_cli oauth_source codex_cli
;;

let scope runtime_id =
  match Runtime.quota_scope_of_runtime_id runtime_id with
  | Some scope -> scope
  | None -> failf "missing fixture scope %s" runtime_id
;;

let claude_script ~marker ~body =
  Printf.sprintf {|#!/bin/sh
set -eu
# The client puts its flags ahead of the subcommand, so the probe arrives as
# `--setting-sources= auth status --json`. Matching the subcommand pair
# anywhere in argv keeps this answering the probe when a flag is added or
# moved; pinning a position sends the probe into the turn body below, which
# answers it with turn output and records a marker line for a call that never
# asked for one.
case " $@ " in
  *" auth status "*)
    printf '%%s\n' '{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"team","apiProvider":"firstParty"}'
    exit 0
    ;;
esac
session=''
model=''
previous=''
for arg in "$@"; do
  if [ "$previous" = --model ]; then model=$arg; fi
  previous=$arg
  case "$arg" in
    --session-id=*) session=${arg#--session-id=} ;;
    --model=*) model=${arg#--model=} ;;
  esac
done
printf '%%s\n' "A:$model" >> %s
emit() { printf '%%s\n' "$1" | sed "s/__SESSION__/$session/g; s/__MODEL__/$model/g"; }
IFS= read -r initialize
request_id=$(printf '%%s' "$initialize" | sed -n 's/.*"request_id":"\([^"]*\)".*/\1/p')
printf '{"type":"control_response","response":{"subtype":"success","request_id":"%%s","response":{}}}\n' "$request_id"
IFS= read -r user_message
%s
while IFS= read -r ignored; do :; done
|} (shell_quote marker) body
;;

let terminal_usage =
  `Assoc [ "input_tokens", `Int 2; "output_tokens", `Int 1;
           "cache_creation_input_tokens", `Int 3; "cache_read_input_tokens", `Int 4 ]
;;

let rejection ?resets_at ?(usage = false) () =
  let rate_limit_info =
    [ "status", `String "rejected"; "rateLimitType", `String "seven_day" ]
    @ (match resets_at with None -> [] | Some at -> [ "resetsAt", `Int at ])
  in
  "emit " ^ shell_quote (Yojson.Safe.to_string
    (`Assoc [ "type", `String "rate_limit_event";
              "session_id", `String "__SESSION__";
              "rate_limit_info", `Assoc rate_limit_info ]))
  ^ "\nemit " ^ shell_quote (Yojson.Safe.to_string
    (`Assoc ([ "type", `String "result"; "subtype", `String "success"; "is_error", `Bool true;
               "session_id", `String "__SESSION__"; "uuid", `String "quota-result";
               "result", `String "quota diagnostic"; "api_error_status", `Int 429;
               "terminal_reason", `String "api_error" ]
      @ (if usage then ["usage", terminal_usage] else []))))
;;

let claude_assistant answer =
  let emit frame = "emit " ^ shell_quote (Yojson.Safe.to_string frame) in
  (* The adapter requires a measured assistant model before a successful
     result can complete. The script fills it from the actual --model argv. *)
  emit
    (`Assoc
       [ "type", `String "assistant"
       ; "parent_tool_use_id", `Null
       ; "session_id", `String "__SESSION__"
       ; "uuid", `String "answer-assistant"
       ; "message", `Assoc
           [ "role", `String "assistant"
           ; "model", `String "__MODEL__"
           ; "content", `List [`Assoc ["type", `String "text"; "text", `String answer]]
           ]
       ])
;;

let claude_answer answer =
  let emit frame = "emit " ^ shell_quote (Yojson.Safe.to_string frame) in
  claude_assistant answer ^ "\n" ^ emit
    (`Assoc [ "type", `String "result"; "subtype", `String "success";
              "usage", terminal_usage; "is_error", `Bool false; "session_id", `String "__SESSION__";
              "uuid", `String "answer-result"; "result", `String answer ])
;;

(* A stand-in for the Codex app-server: it answers the handshake, accepts
   turn/start, then ends the turn with [terminal]. The request order is the
   client's (initialize, initialized, account/read, thread/start, turn/start);
   the replies are the ones test_runtime_codex_app_server.ml drives the same
   client with. *)
let codex_script ~marker ~terminal =
  let reply line = "printf '%s\\n' " ^ shell_quote line in
  String.concat "\n"
    [ "#!/bin/sh"
    ; "set -eu"
    ; "printf 'C\\n' >> " ^ shell_quote marker
    ; "IFS= read -r request"
    ; reply
        {|{"id":1,"result":{"userAgent":"fixture/0.147.0","codexHome":"/tmp/codex","platformFamily":"unix","platformOs":"linux"}}|}
    ; "IFS= read -r request"
    ; "IFS= read -r request"
    ; reply
        {|{"id":2,"result":{"account":{"type":"chatgpt","email":"fixture@example.test","planType":"pro"},"requiresOpenaiAuth":true}}|}
    ; "IFS= read -r request"
    ; reply {|{"id":3,"result":{"thread":{"id":"thread-1"},"model":"gpt-fixture","isolatedDynamicTools":true}}|}
    ; "IFS= read -r request"
    ; reply {|{"id":4,"result":{"turn":{"id":"turn-1"}}}|}
    ; reply terminal
    ; "while IFS= read -r ignored; do :; done"
    ; ""
    ]
;;

(* The weekly limit, as the app-server reports it: a terminal [error] whose
   [codexErrorInfo] is [usageLimitExceeded]. The reset time is only in the
   message text. *)
let codex_usage_limit =
  {|{"method":"error","params":{"threadId":"thread-1","turnId":"turn-1","willRetry":false,"error":{"message":"You've hit your usage limit. Try again at Sep 26th, 2026 5:33 PM.","codexErrorInfo":"usageLimitExceeded","additionalDetails":null}}}|}
;;

(* A failed turn that names no cause. *)
let codex_turn_failed =
  {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"fixture provider rejection"}}}}|}
;;

(* A stand-in for agy over ACP: it answers initialize and session/new, and
   ends each session/prompt with one message chunk and [end_turn]. Any other
   request gets an empty result. *)
let acp_script ~marker =
  Printf.sprintf {|#!/usr/bin/env python3
import json
import sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    req_id = msg.get("id")
    if method is None or req_id is None:
        continue
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "protocolVersion": 1, "agentCapabilities": {}}})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "sessionId": "quota-b", "configOptions": [],
            "models": {"currentModelId": "gemini-fixture",
                       "availableModels": [{"modelId": "gemini-fixture", "name": "Gemini Fixture"}]}}})
    elif method == "session/prompt":
        with open(%s, "a") as calls:
            calls.write("B\n")
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "quota-b",
            "update": {"sessionUpdate": "agent_message_chunk",
                       "content": {"type": "text", "text": "{\"verdict\":\"pass\"}"}}}})
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "stopReason": "end_turn",
            "usage": {"inputTokens": 100, "outputTokens": 7, "totalTokens": 107}}})
    else:
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
|} (Yojson.Safe.to_string (`String marker))
;;

let with_quota_fixture f =
  let dir = Filename.temp_dir "cli-quota-adapter" "" |> Unix.realpath in
  let path name = Filename.concat dir name in
  let marker = path "calls" in
  let claude_cli = path "claude" in
  let agy_cli = path "agy" in
  let codex_cli = path "codex" in
  let oauth_source = path "oauth.json" in
  let config_path = path "runtime.toml" in
  let load_config text =
    write_file ~path:config_path ~perm:0o600 text;
    match Runtime.init_default ~config_path with
    | Ok () -> ()
    | Error detail -> failf "quota fixture must initialize: %s" detail
  in
  Fun.protect
    ~finally:(fun () ->
      Runtime_quota_window.reset_for_testing ();
      Fs_compat.remove_tree dir)
    (fun () ->
      Runtime_quota_window.reset_for_testing ();
      write_file ~path:marker ~perm:0o600 "";
      write_file ~path:oauth_source ~perm:0o600 (Masc_test_deps.antigravity_oauth_fixture "quota-fixture");
      write_file ~path:claude_cli ~perm:0o700 (claude_script ~marker ~body:(rejection ()));
      write_file ~path:agy_cli ~perm:0o700 (acp_script ~marker);
      write_file ~path:codex_cli ~perm:0o700 (codex_script ~marker ~terminal:codex_usage_limit);
      let catalog = quota_fixture ~claude_cli ~agy_cli ~codex_cli ~oauth_source in
      Runtime.enter_setup_required ~reason:Runtime_startup_state.Config_missing ();
      load_config catalog;
      Eio_main.run (fun env ->
        Eio_context.set_env env;
        Eio.Switch.run (fun sw ->
          Eio_context.with_test_env
            ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
            ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
            (fun () -> f ~dir ~path ~marker ~claude_cli ~load_config ~env))))
;;

let calls marker =
  let ch = open_in marker in
  Fun.protect ~finally:(fun () -> close_in ch) (fun () ->
    let rec read acc =
      match input_line ch with
      | line -> read (line :: acc)
      | exception End_of_file -> List.rev acc
    in read [])
;;

let walk_real ~env ~dir slots = walk ~env ~base_dir:dir slots

(* Claude Code, Codex and an ACP host all return what the model writes, so
   every official slot is told the Agent Core sentence. *)
let test_every_official_slot_keeps_the_agent_core_sentence () =
  with_quota_fixture (fun ~dir:_ ~path:_ ~marker:_ ~claude_cli:_ ~load_config:_ ~env:_ ->
    let prompt_for runtime_id =
      let seen = ref None in
      let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt =
        seen := Some prompt;
        Ok {|{"verdict":"pass"}|}
      in
      match run ~runner ~runtime_id () with
      | Error failure -> failf "must succeed: %s" (Cli_oneshot.failure_to_string failure)
      | Ok _ ->
        (match !seen with
         | Some prompt -> prompt
         | None -> fail "the runner never saw a prompt")
    in
    let written = Exact_output.schema_instruction_text requirement in
    List.iter
      (fun runtime_id ->
         check bool (runtime_id ^ " keeps the Agent Core sentence") true
           (String.ends_with ~suffix:written (prompt_for runtime_id)))
      [ a1; b; c ])
;;

(* Use the real CLI admission and requirement handling. The runner owns
   only the external dispatch: it captures the native channel and supplies
   the bytes that the lane and domain readers must check. *)
let delivered_schema ~dir ?(minimum_guarantee = Exact_output.Json_syntax) runtime_id schema answer =
  let requirement = Exact_output.make_output_requirement ~schema ~minimum_guarantee in
  let seen = ref None in
  let runner ~runtime ~system_prompt:_ ~output_schema ~prompt =
    check bool "the prompt keeps every constraint" true
      (String.ends_with ~suffix:(Exact_output.schema_instruction_text requirement) prompt);
    seen := Cli_oneshot.output_schema_for_runtime runtime output_schema;
    Ok (Yojson.Safe.to_string answer)
  in
  match Cli_oneshot.run ~runner ~base_dir:dir ~runtime_id ~system_prompt:"Read the evidence."
          ~requirement ~prompt:"What changed?" () with
  | Error failure -> fail (Cli_oneshot.failure_to_string failure)
  | Ok reply -> !seen, reply
;;

let test_world_cli_citations () =
  with_quota_fixture (fun ~dir ~path:_ ~marker:_ ~claude_cli:_ ~load_config:_ ~env:_ ->
    let module Evidence = Server_world_evidence in
    let get = function Ok value -> value | Error reason -> fail reason in
    let row title = `Assoc ["kind", `String "board"; "state", `String "public";
                            "title", `String title; "text", `String title] in
    let request = `Assoc ["mode", `String "observe"; "theme", `String "harbor"; "question", `Null;
                          "focus", `Int 2; "incomplete", `List [];
                          "evidence", `List [row "ferry"; row "tide"]]
                  |> Yojson.Safe.to_string |> Evidence.read |> get in
    let ledger = match Server_world_memory.read ~base_path:dir ~reads_keeper:(Fun.const true)
        ~target:(Evidence.target request) ~period:None (Evidence.references request) with
      | Ok ledger -> ledger
      | Error _ -> fail "expected a public scene"
    in
    let draft = Evidence.narrate (get (Evidence.prepare request ledger)) [] in
    let answer ns = `Assoc ["text", `String "High tide"; "sources", `List (List.map (fun n -> `Int n) ns)] in
    let field name json = Yojson.Safe.Util.member name json in
    let sources json = json |> field "properties" |> field "sources" in
    let channel label option = match option with Some json -> json | None -> fail label in
    List.iter (fun runtime_id ->
      let receive ns = delivered_schema ~dir runtime_id draft.schema (answer ns) in
      let output, ok = receive [2] in
      ignore (get (draft.decode ok));
      let wire = sources (channel "expected a schema channel" output) in
      check bool "the native array has no uniqueItems or contains" true
        (field "uniqueItems" wire = `Null && field "contains" wire = `Null);
      check bool "the entire offered list still travels" true
        (field "items" wire |> field "enum" = `List [`Int 1; `Int 2]);
      List.iter (fun ns ->
        let _, reply = receive ns in
        check bool "the domain refuses a missed pin, duplicate or invented citation"
          true (Result.is_error (draft.decode reply))) [[1]; [2; 2]; [3]];
      let required, _ = delivered_schema ~dir ~minimum_guarantee:Exact_output.Provider_schema
          runtime_id draft.schema (answer [2]) in
      check bool "explicit provider enforcement never relaxes the contract" true
        (required = Some draft.schema))
      [a1; c];
    let acp, _ = delivered_schema ~dir b draft.schema (answer [2]) in
    check bool "a prompt-only client gets no native schema" true (Option.is_none acp))
;;

let test_cli_search_choices () =
  with_quota_fixture (fun ~dir ~path:_ ~marker:_ ~claude_cli:_ ~load_config:_ ~env:_ ->
    let plan size =
      let selected = List.init size (fun index ->
        let id = "f" ^ string_of_int (index + 1) in
        let fact = Masc.Workspace_memory_ledger.Ordinary
            { keeper_id = "harbor"; claim_sha256 = Agent_core_sha256.hex id } in
        id, { Masc.Workspace_memory_ledger.fact; claim = id }) in
      Masc.Workspace_memory_search_plan.contract ~selected
    in
    let member = Yojson.Safe.Util.member in
    let wire runtime_id (schema, _) =
      match fst (delivered_schema ~dir runtime_id schema (`Assoc [])) with
      | Some schema -> schema |> member "properties" |> member "searches"
      | None -> fail "expected a client schema"
    in
    let column name array = array |> member "items" |> member "properties" |> member name in
    let pair = plan 2 in
    let claude = wire a1 pair and codex = wire c pair in
    check bool "Claude retains nonempty arrays without unsupported bounds" true
      (member "minItems" claude = `Int 1 && member "maxItems" claude = `Null
       && member "minimum" (column "per_query" claude) = `Null
       && member "maximum" (column "per_query" claude) = `Null);
    check bool "Codex receives the row and result bounds" true
      (member "minItems" codex = `Int 2 && member "maxItems" codex = `Int 2
       && member "minimum" (column "per_query" codex) = `Int 1);
    let schema, read = pair in
    let row ?(lines = "") id =
      `Assoc ["fact_id", `String id; "per_query", `Int 1; "alternative_lines", `String lines] in
    let limit = Masc.World_memory_search.max_words in
    let words = List.init limit string_of_int in
    let full = String.concat " " (List.take (limit - 1) words) ^ "\nharbor" in
    let over = full ^ " ferry" in
    List.iter (fun channel ->
      let pattern =
        column "alternative_lines" channel |> member "pattern" |> Yojson.Safe.Util.to_string
      in
      let accepts = Re.execp (Re.compile (Re.Pcre.re pattern)) in
      List.iter (fun text ->
        check bool "the client pattern admits valid searches" true (accepts text))
        [""; "night harbor\n야간 부두"; full; String.concat "\n" words];
      List.iter (fun text ->
        check bool "the native field excludes an extra word or a blank line" false (accepts text))
        [over; "night harbor\n\nferry"])
      [claude; codex];
    List.iter (fun runtime_id ->
      let receive rows =
        let _, reply = delivered_schema ~dir runtime_id schema (`Assoc ["searches", `List rows]) in
        read reply
      in
      check bool "one plan cannot cover two facts" true
        (receive [row "f1"] = Error Masc.Workspace_memory_search_plan.Wrong_count);
      check bool "the same identity cannot cover two facts" true
        (receive [row "f1"; row "f1"] = Error Masc.Workspace_memory_search_plan.Repeated_subject);
      check bool "even a client ignoring the pattern cannot exceed the combined allowance" true
        (receive [row ~lines:over "f1"; row "f2"]
         = Error Masc.Workspace_memory_search_plan.Alternative_words);
      check bool "a complete response can reorder the facts" true
        (Result.is_ok (receive [row "f2"; row ~lines:full "f1"])))
      [a1; b; c];
    let choices size = member "enum" (column "fact_id" (wire c (plan size))) in
    check int "the complete choice list at the provider boundary" 1_000
      (choices 1_000 |> Yojson.Safe.Util.to_list |> List.length);
    check bool "never present a prefix as all the choices" true (choices 1_001 = `Null);
    let vocabulary size prefix =
      let values = List.init size (fun n -> `String (prefix ^ string_of_int n)) in
      `Assoc ["type", `String "string"; "enum", `List values] in
    let named first second =
      `Assoc ["type", `String "object"; "properties", `Assoc [
        "contains", first; "maxItems", second];
        "required", `List [`String "contains"; `String "maxItems"];
        "additionalProperties", `Bool false] in
    let properties id schema = match fst (delivered_schema ~dir id schema (`Assoc [])) with
      | Some schema -> member "properties" schema
      | None -> fail "expected schema properties"
    in
    let long = named (vocabulary 251 (String.make 60 'a')) (vocabulary 1 "contains") in
    check bool "constraint names used as property names and values remain data" true
      (properties a1 long = member "properties" long);
    let projected = properties c long in
    check bool "a long enum keeps its property and type, never a shortened set" true
      (member "contains" projected = `Assoc ["type", `String "string"]
       && member "maxItems" projected = member "maxItems" (member "properties" long));
    let korean = vocabulary 251 (String.concat "" (List.init 20 (fun _ -> "항"))) in
    let several = properties c (named korean (vocabulary 750 "port")) in
    check bool "count code points per enum and values across the request" true
      (member "contains" several = korean
       && member "maxItems" several = `Assoc ["type", `String "string"]);
    let alternatives value =
      `Assoc ["anyOf", `List [value; `Assoc ["type", `String "integer"; "minimum", `Int 2]]]
    in
    let choice count =
      `Assoc ["type", `String "string"; "enum", `List [`String (String.make count 'a')]]
    in
    let fixed = `Assoc ["type", `String "string"; "const", `String "항"] in
    let branches id shape =
      properties id (named (alternatives shape) fixed) |> member "contains"
      |> member "anyOf" |> Yojson.Safe.Util.to_list
    in
    let allowance = 120_000 - String.length "contains" - String.length "maxItems" - 1 in
    let fits = choice allowance in
    check bool "reserve later property names and a Unicode constant before a nested enum"
      true (List.hd (branches c fits) = fits
            && member "enum" (List.hd (branches c (choice (allowance + 1)))) = `Null);
    check bool "the numeric branch also respects the Claude contract" true
      (branches a1 korean = [korean; `Assoc ["type", `String "integer"]]))
;;

let test_real_quota_reorders_siblings_and_next_walk () =
  with_quota_fixture (fun ~dir ~path:_ ~marker ~claude_cli:_ ~load_config:_ ~env ->
    let require_b = function
      | Ok (runtime_id, _) -> check string "other account answered" b runtime_id
      | Error failures -> failf "walk failed: %s"
          (String.concat "; " (List.map Cli_oneshot.failure_to_string failures))
    in
    walk_real ~env ~dir [a1; a2; b] |> require_b;
    check (list string) "new rejection advances to B before sibling" ["A:claude-sonnet-5"; "B"] (calls marker);
    check bool "sibling shares observed quota" true
      (Runtime_quota_window.is_exhausted ~scope:(scope a2) ~now:(Time_compat.now ()));
    walk_real ~env ~dir [a1; a2; b] |> require_b;
    check (list string) "next request begins with B" ["A:claude-sonnet-5"; "B"; "B"] (calls marker);
    match walk_real ~env ~dir [a1; a2] with
    | Ok _ -> fail "both exhausted siblings must fail"
    | Error failures ->
      check int "exhausted candidates remain eligible" 2 (List.length failures);
      check (list string) "same-account tail retains declaration order"
        ["A:claude-sonnet-5"; "B"; "B"; "A:claude-sonnet-5"; "A:claude-opus-5-5"] (calls marker);
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope:(scope b);
      write_file ~path:marker ~perm:0o600 "";
      walk_real ~env ~dir [a1; a2; b] |> require_b;
      check (list string) "all scopes exhausted still try every declared candidate"
        ["A:claude-sonnet-5"; "A:claude-opus-5-5"; "B"] (calls marker);
      check bool "separate adapter success clears its observation" false
        (Runtime_quota_window.is_exhausted ~scope:(scope b) ~now:(Time_compat.now ())))
;;

let test_provider_reset_and_success_before_json_validation () =
  with_quota_fixture (fun ~dir ~path:_ ~marker ~claude_cli ~load_config:_ ~env ->
    let account = scope a1 in
    write_file ~path:claude_cli ~perm:0o700
      (claude_script ~marker ~body:("emit " ^ shell_quote
        {|{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"__SESSION__","uuid":"execution-error-result","result":"quota diagnostic words without a typed quota"}|}));
    ignore (walk_real ~env ~dir [a1]);
    check bool "ordinary execution errors do not invent quota evidence" false
      (Runtime_quota_window.is_exhausted ~scope:account ~now:(Time_compat.now ()));
    (* Absolute reset, deliberately beyond the fixture's execution time. *)
    let resets_at = int_of_float (Time_compat.now ()) + 3600 in
    write_file ~path:claude_cli ~perm:0o700
      (claude_script ~marker ~body:(rejection ~resets_at ()));
    ignore (walk_real ~env ~dir [a1]);
    check (option (float 0.0)) "provider absolute reset retained"
      (Some (float_of_int resets_at))
      (Runtime_quota_window.active_until ~scope:account ~now:(Time_compat.now ()));
    write_file ~path:claude_cli ~perm:0o700
      (claude_script ~marker ~body:(claude_answer "not JSON"));
    let calls_before = calls marker in
    (match walk_real ~env ~dir [a1] with
     | Error [Cli_oneshot.Held { runtime_id; until }] ->
       check string "the slot inside the stated reset is held" a1 runtime_id;
       check (float 0.0) "until the reset the refusal stated" (float_of_int resets_at) until
     | Ok _ | Error _ -> fail "a slot inside its provider's stated reset must not be called");
    check (list string) "the client is not started inside a stated reset" calls_before
      (calls marker);
    (* Only the walk reads the standing, so [run] sends a call inside the
       stated reset. The account serves it, also when the answer is not the
       JSON that was asked for, so the provider opened the window early. *)
    (match Cli_oneshot.run ~base_dir:dir ~runtime_id:a1 ~system_prompt:"" ~requirement
             ~prompt:"Judge this." () with
     | Error (Cli_oneshot.Invalid_json_output _) -> ()
     | Error _ | Ok _ -> fail "transport success must still fail strict domain JSON parsing");
    check bool "an answer to a call sent after the statement ends its rest" false
      (Runtime_quota_window.is_exhausted ~scope:account ~now:(Time_compat.now ()));
    Runtime_quota_window.reset_for_testing ();
    Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope:account;
    (match walk_real ~env ~dir [a1] with
     | Error [Cli_oneshot.Invalid_json_output _] -> ()
     | _ -> fail "transport success must still fail strict domain JSON parsing");
    check bool "transport success clears observation despite invalid JSON" false
      (Runtime_quota_window.is_exhausted ~scope:account ~now:(Time_compat.now ())))
;;

(* The walk reads the standing again before each dispatch, so the reset one
   slot's refusal states holds its sibling on the same account before the
   sibling is called. With a refusal that states no reset the sibling is still
   called (test_real_quota_reorders_siblings_and_next_walk). *)
let test_a_stated_reset_holds_the_sibling_before_its_dispatch () =
  with_quota_fixture (fun ~dir ~path:_ ~marker ~claude_cli ~load_config:_ ~env ->
    let resets_at = int_of_float (Time_compat.now ()) + 3600 in
    write_file ~path:claude_cli ~perm:0o700
      (claude_script ~marker ~body:(rejection ~resets_at ()));
    match walk_real ~env ~dir [a1; a2] with
    | Error [Cli_oneshot.Execution_failed {runtime_id = first; _};
             Cli_oneshot.Held {runtime_id = second; until}] ->
      check string "the first slot was called" a1 first;
      check string "its sibling on the same account was held" a2 second;
      check (float 0.0) "until the reset the refusal stated" (float_of_int resets_at) until;
      check (list string) "only the first slot started its client" ["A:claude-sonnet-5"]
        (calls marker)
    | Ok _ | Error _ -> fail "the sibling must be held by the reset the first refusal stated")
;;

(* A Codex account out of usage must leave the same record a Claude quota
   refusal leaves, or every exact-lane walk sends its next judgment to the
   spent account first (2026-09-25: 3,135 and 739 usageLimitExceeded
   refusals on two Codex slots). On main the one-shot path recorded nothing:
   the account was not exhausted after the refusal, and the second walk
   began with C again. *)
let test_codex_usage_limit_is_read_by_the_next_walk () =
  with_quota_fixture (fun ~dir ~path ~marker ~claude_cli:_ ~load_config:_ ~env ->
    let codex_cli = path "codex" in
    let account = scope c in
    let require_b = function
      | Ok (runtime_id, _) -> check string "the other account answered" b runtime_id
      | Error failures -> failf "walk failed: %s"
          (String.concat "; " (List.map Cli_oneshot.failure_to_string failures))
    in
    write_file ~path:codex_cli ~perm:0o700
      (codex_script ~marker ~terminal:codex_turn_failed);
    (match walk_real ~env ~dir [c] with
     | Error [Cli_oneshot.Execution_failed { runtime_id; _ }] ->
       check string "the Codex slot failed" c runtime_id
     | Ok _ | Error _ -> fail "a failed Codex turn must fail its only slot");
    check bool "a Codex failure that names no spent usage records no quota" false
      (Runtime_quota_window.is_exhausted ~scope:account ~now:(Time_compat.now ()));
    write_file ~path:codex_cli ~perm:0o700
      (codex_script ~marker ~terminal:codex_usage_limit);
    write_file ~path:marker ~perm:0o600 "";
    walk_real ~env ~dir [c; b] |> require_b;
    check (list string) "the spent account was asked, then the next slot" ["C"; "B"]
      (calls marker);
    check bool "the usage-limit refusal is recorded for the Codex account" true
      (Runtime_quota_window.is_exhausted ~scope:account ~now:(Time_compat.now ()));
    check (option (float 0.0)) "the refusal states no typed reset, so none is invented" None
      (Runtime_quota_window.active_until ~scope:account ~now:(Time_compat.now ()));
    walk_real ~env ~dir [c; b] |> require_b;
    check (list string) "the next walk begins with the account that can answer"
      ["C"; "B"; "B"] (calls marker))
;;

let runtime_exn id =
  match Runtime.get_runtime_by_id id with
  | Some runtime -> runtime
  | None -> failf "missing fixture runtime %s" id
;;

let candidate_state runtime =
  Runtime_candidate_backpressure.candidate_backpressure ~now:(Time_compat.now ())
    ~candidate:runtime.Runtime_instance.candidate_backpressure
;;

(* A rate limit without a usable Retry-After states no time, so an exact walk
   still calls the slot; one
   with a stated Retry-After would hold it and the answer under test would
   never arrive. *)
let seed_candidate runtime =
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  let noted_at = Time_compat.now () in
  Runtime_candidate_backpressure.note_rate_limit_at ~noted_at ~candidate ~retry_after:None;
  Runtime_candidate_backpressure.note_failed_attempt_at ~noted_at ~candidate
    ~failure:Runtime_candidate_backpressure.Network_transient
    ~recorded_by:(Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"fixture-owner");
  match candidate_state runtime with
  | Some { Runtime_candidate_backpressure.rate_limit =
             Some (Unknown_scope_rate_limit { noted_at = rate_at; _ });
           failed_attempt = Some (Failed_attempt { noted_at = failure_at; _ }) } ->
    check (float 0.) "the throttle was installed" noted_at rate_at;
    check (float 0.) "the failed attempt was installed" noted_at failure_at
  | Some _ | None -> fail "the dispatched candidate must carry both marks"
;;

let codex_error_terminal info =
  Yojson.Safe.to_string
    (`Assoc ["method", `String "error"; "params", `Assoc
      ["threadId", `String "thread-1"; "turnId", `String "turn-1";
       "willRetry", `Bool false; "error", `Assoc
         ["message", `String "fixture refusal"; "codexErrorInfo", `String info;
          "additionalDetails", `Null]]])
;;

let test_official_client_is_the_only_standing_writer () =
  with_quota_fixture (fun ~dir ~path:_ ~marker ~claude_cli:_ ~load_config:_ ~env ->
    let runtime = runtime_exn c in
    let proceed _ = Ok () in
    ignore (Slots.walk
      ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env) ~base_dir:dir
      ~caller:Lane.Keeper_work ~messages:[] ~requirement
      ~cli_request:(Some { Slots.system_prompt = ""; prompt = "Judge this." })
      ~before_measurement_dispatch:proceed ~on_measurement_terminal:proceed
      ~before_dispatch:proceed ~validate_http:(fun _ -> Exact_output.Accept ())
      ~validate_cli:(fun _ -> Ok ()) ~before_cli_visit:(fun ~runtime_id:_ -> Ok ())
      ~on_failed:(fun ~failed:_ -> Ok ())
      ~on_advance:(fun ~failed:_ ~next:_ -> Ok ())
      [Slots.Cli_slot { runtime_id = c; runtime = Some runtime }]);
    check (list string) "one client call" ["C"] (calls marker);
    check bool "the spent account is recorded" true
      (Runtime_quota_window.is_exhausted ~scope:(scope c) ~now:(Time_compat.now ()));
    check bool "the walk does not turn quota into a second throttle" true
      (Option.is_none (candidate_state runtime)))
;;

let test_acp_final_usage_sees_the_answer_once () =
  with_quota_fixture (fun ~dir ~path:_ ~marker:_ ~claude_cli:_ ~load_config:_ ~env:_ ->
    let original = runtime_exn b in
    let scope = scope b in
    seed_candidate original;
    let callbacks = ref 0 in
    let on_usage _ =
      incr callbacks;
      check bool "ACP publishes before final usage" true
        (Option.is_none (candidate_state original));
      Runtime_credential_refusal.note_refused ~scope ~at:(Float.succ (Time_compat.now ()))
        Runtime_credential_refusal.Credential_rejected in
    Fun.protect ~finally:(fun () -> Runtime_credential_refusal.note_answered ~scope) @@ fun () ->
    (match Masc.Official_client_oneshot.run_with_images ~on_usage
       ~caller:Masc.Official_client_oneshot.Operator ~images:[]
       ~base_dir:dir ~runtime:original ~system_prompt:"" ~prompt:"Judge this." () with
     | Ok _ -> ()
     | Error error -> failf "ACP fixture: %s"
         (Masc.Official_client_oneshot.failure_detail ~runtime_id:b error));
    check int "one final usage record" 1 !callbacks;
    check bool "a callback's newer refusal survives" true
      (Option.is_some (Runtime_credential_refusal.refused_at ~scope)))
;;

let test_preseeded_rate_dispatches_other_cli_candidate () =
  with_quota_fixture (fun ~dir ~path:_ ~marker ~claude_cli:_ ~load_config:_ ~env ->
    let original = runtime_exn a1 in
    Runtime_candidate_backpressure.note_rate_limit
      ~candidate:original.candidate_backpressure ~retry_after:(Some 3600.);
    (match walk_real ~env ~dir [a1; b] with
     | Ok (id, _) -> check string "unrested actual adapter dispatched first" b id
     | Error _ -> fail "unrested adapter must answer");
    check (list string) "A never dispatched" ["B"] (calls marker);
    check bool "B answer does not clear A" true (Option.is_some (candidate_state original));
    match walk_slots ~env ~base_dir:dir [a1; "missing.runtime"; b] with
    | Some (id, _), [ Cli_oneshot.Held { runtime_id = held; until = _ };
                      Cli_oneshot.Unknown_runtime { runtime_id = unknown } ] ->
      check string "the unrested slot answered" b id;
      check string "the slot inside its provider's Retry-After is held" a1 held;
      check string "an unknown declared identity is called and never held" "missing.runtime"
        unknown;
      check (list string) "A is still never dispatched" ["B"; "B"] (calls marker)
    | Some _, _ | None, _ ->
      fail "the held slot must be passed and the unknown one called before B answers")
;;

let test_real_rate_is_candidate_only_across_walks () =
  with_quota_fixture (fun ~dir ~path ~marker ~claude_cli:_ ~load_config:_ ~env ->
    let runtime = runtime_exn c in
    let codex_cli = path "codex" in
    write_file ~path:codex_cli ~perm:0o700
      (codex_script ~marker ~terminal:(codex_error_terminal "rateLimitExceeded"));
    let require_b = function
      | Ok (id, _) -> check string "other candidate answered" b id
      | Error _ -> fail "other candidate must answer" in
    walk_real ~env ~dir [c; b] |> require_b;
    (match candidate_state runtime with
     | Some {Runtime_candidate_backpressure.rate_limit=Some _; failed_attempt=None} -> ()
     | Some _ | None -> fail "typed rate must record candidate rate only");
    check bool "coarse rate does not exhaust shared account" false
      (Runtime_quota_window.is_exhausted ~scope:(scope c) ~now:(Time_compat.now ()));
    walk_real ~env ~dir [c; b] |> require_b;
    check (list string) "a separate walk sees actual adapter refusal" ["C"; "B"; "B"] (calls marker);
    Runtime_candidate_backpressure.For_testing.reset ~candidate:runtime.candidate_backpressure;
    write_file ~path:codex_cli ~perm:0o700
      (codex_script ~marker ~terminal:(codex_error_terminal "serverOverloaded"));
    (match walk_slots ~codex_tools:`None ~env ~base_dir:dir [c] with
     | None, [Cli_oneshot.Execution_failed
         { cause = Masc.Official_client_oneshot.Codex_failure
             (Runtime_codex_error.Turn_failed { codex_error_info = Some Server_overloaded; _ }); _ }] -> ()
     | _ -> fail "the isolated client must reach the turn and report overload");
    check bool "overload creates no ownerless failure or rate" true
      (Option.is_none (candidate_state runtime));
    let recorder = Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"existing-walk" in
    Runtime_candidate_backpressure.note_failed_attempt ~candidate:runtime.candidate_backpressure
      ~failure:Runtime_candidate_backpressure.Network_transient ~recorded_by:recorder;
    ignore (walk_real ~env ~dir [c]);
    match candidate_state runtime with
    | Some {Runtime_candidate_backpressure.rate_limit=None;
            failed_attempt=Some (Runtime_candidate_backpressure.Failed_attempt {recorded_by; _})} ->
      check bool "ownerless overload preserves existing failure owner" true
        (Runtime_candidate_backpressure.same_recorder recorder recorded_by)
    | Some _ | None -> fail "existing owner observation must survive ownerless overload")
;;

let test_dispatch_observer_keeps_actual_runtime () =
  with_quota_fixture (fun ~dir ~path ~marker ~claude_cli:_ ~load_config ~env:_ ->
    let original = runtime_exn a1 in
    let replacement_cli = path "replacement-claude" in
    write_file ~path:replacement_cli ~perm:0o700
      (claude_script ~marker ~body:(claude_answer {|{"replacement":true}|}));
    let observe = function
      | Cli_oneshot.Dispatching _ -> load_config (fixture ~claude_cli:replacement_cli ())
      | Cli_oneshot.Raw_response _ -> () in
    (match Cli_oneshot.run ~observe ~base_dir:dir ~runtime_id:a1 ~system_prompt:""
       ~requirement ~prompt:"Judge this." () with
     | Error (Cli_oneshot.Execution_failed {cause=Masc.Official_client_oneshot.Claude_failure
         (Runtime_claude_error.Quota_blocked _); _}) -> ()
     | Error _ | Ok _ -> fail "default transport must execute the admitted original runtime");
    let replacement = runtime_exn a1 in
    check bool "rebind made a new candidate" false
      (original.candidate_backpressure == replacement.candidate_backpressure);
    check (list string) "only the original rejecting adapter ran" ["A:claude-sonnet-5"] (calls marker))
;;

let test_rate_observation_stays_on_dispatch_snapshot () =
  with_quota_fixture (fun ~dir ~path ~marker ~claude_cli ~load_config ~env:_ ->
    let original = runtime_exn c in
    write_file ~path:(path "codex") ~perm:0o700
      (codex_script ~marker ~terminal:(codex_error_terminal "rateLimitExceeded"));
    let replacement_cli = path "replacement-codex" in
    let observe = function
      | Cli_oneshot.Dispatching _ ->
        load_config (quota_fixture ~claude_cli ~agy_cli:(path "agy")
          ~codex_cli:replacement_cli ~oauth_source:(path "oauth.json"))
      | Cli_oneshot.Raw_response _ -> () in
    (match Cli_oneshot.run ~observe ~base_dir:dir ~runtime_id:c ~system_prompt:""
       ~requirement ~prompt:"Judge this." () with
     | Error (Cli_oneshot.Execution_failed _) -> ()
     | Error _ | Ok _ -> fail "original rate-refused adapter must fail its turn");
    let replacement = runtime_exn c in
    check bool "rebind has another candidate cell" false
      (original.candidate_backpressure == replacement.candidate_backpressure);
    (match candidate_state original with
     | Some {Runtime_candidate_backpressure.rate_limit=Some _; failed_attempt=None} -> ()
     | Some _ | None -> fail "rate observation must stay on original candidate");
    check bool "replacement never receives original refusal" true
      (Option.is_none (candidate_state replacement));
    check (list string) "original Codex adapter actually ran" ["C"] (calls marker))
;;

let seed_claude_answer ~claude_cli ~marker original =
  let scope = Runtime_instance.quota_scope_of_runtime original in
  seed_candidate original;
  let now = Time_compat.now () in
  Runtime_quota_window.note_observed_exhausted_at ~now:(now -. 1.)
    ~source:Runtime_quota_window.Provider_quota_refused ~scope;
  check bool "the account starts exhausted" true (Runtime_quota_window.is_exhausted ~scope ~now);
  write_file ~path:claude_cli ~perm:0o700 (claude_script ~marker ~body:(claude_answer "not JSON"))
;;

let test_success_observation_precedes_json () =
  with_quota_fixture (fun ~dir ~path:_ ~marker ~claude_cli ~load_config:_ ~env ->
    let original = runtime_exn a1 in
    seed_claude_answer ~claude_cli ~marker original;
    (match walk_real ~env ~dir [a1] with
     | Error [Cli_oneshot.Invalid_json_output _] -> ()
     | Ok _ | Error _ -> fail "actual answer must reach strict JSON rejection");
    check bool "transport answer clears candidate despite JSON rejection" true
      (Option.is_none (candidate_state original)))
;;

(* A terminal frame leaves the process waiting for EOF on stdin.
   Mark cleanup only after EOF. The Claude admission probe exits before
   the final command. Ignore TERM so the marker runs on a normal reap. *)
let mark_at_eof ~finished script =
  "#!/bin/sh\ntrap '' TERM\n" ^ script ^ "\nprintf 'closed\\n' > " ^ shell_quote finished ^ "\n"
;;

let test_codex_refusal_before_reap () =
  with_quota_fixture (fun ~dir ~path ~marker ~claude_cli:_ ~load_config:_ ~env ->
    let finished = path "codex-closed" in
    let observed = ref [] in
    write_file ~path:(path "codex") ~perm:0o700
      (codex_script ~marker ~terminal:(codex_error_terminal "rateLimitExceeded")
       |> mark_at_eof ~finished);
    let module Pressure = Runtime_candidate_backpressure in
    Fun.protect ~finally:(fun () -> Pressure.install_rest_observer ignore) (fun () ->
      Pressure.install_rest_observer (fun () ->
        observed := Sys.file_exists finished :: !observed);
      (match walk_real ~env ~dir [c] with
       | Error [Cli_oneshot.Execution_failed _] -> ()
       | _ -> fail "the only candidate refused"));
    check bool "Codex reached EOF" true (Sys.file_exists finished);
    check (list bool) "one rate observation before EOF" [false] (List.rev !observed))
;;

let test_claude_answer_before_reap ~interrupt () =
  with_quota_fixture (fun ~dir ~path ~marker ~claude_cli ~load_config:_ ~env:_ ->
    let finished = path "claude-closed" in
    let runtime = runtime_exn a1 in
    seed_candidate runtime;
    let observed = ref [] in
    write_file ~path:claude_cli ~perm:0o700
      (claude_script ~marker ~body:(claude_answer "done") |> mark_at_eof ~finished);
    let on_usage (usage : Panel_types.usage) =
      observed := (Sys.file_exists finished, Option.is_none (candidate_state runtime),
                   (usage.input_tokens, usage.output_tokens))
                  :: !observed;
      if interrupt then raise Masc.Keeper_registry_types.Operator_interrupt in
    (match Masc.Official_client_oneshot.run_with_images ~on_usage
       ~caller:Masc.Official_client_oneshot.Operator ~images:[]
       ~base_dir:dir ~runtime ~system_prompt:"" ~prompt:"Judge this." () with
     | Ok _ -> check bool "interruption must propagate" false interrupt
     | exception Masc.Keeper_registry_types.Operator_interrupt ->
       check bool "interruption came from final usage" true interrupt
     | Error error -> failf "Claude adapter failed: %s"
         (Masc.Official_client_oneshot.failure_detail ~runtime_id:a1 error));
    check bool "success survives cleanup" true (Option.is_none (candidate_state runtime));
    check bool "Claude reached EOF" true (Sys.file_exists finished);
    check (list (triple bool bool (pair (option int) (option int)))) "one answer before final usage and EOF"
      [false, true, (Some 9, Some 1)] (List.rev !observed))
;;

let test_claude_refusal_usage ~measured ~broken () =
  with_quota_fixture (fun ~dir ~path:_ ~marker ~claude_cli ~load_config:_ ~env:_ ->
    let runtime = runtime_exn a1 in
    let scope = Runtime_instance.quota_scope_of_runtime runtime in
    let events = ref [] in
    let body =
      (if measured then claude_assistant "partial" ^ "\n" else "")
      ^ rejection ~usage:true () in
    write_file ~path:claude_cli ~perm:0o700 (claude_script ~marker ~body);
    let on_usage (usage : Panel_types.usage) =
      let held = Runtime_quota_window.is_exhausted ~scope ~now:(Time_compat.now ()) in
      events := (held, usage.input_tokens, usage.output_tokens) :: !events;
      if broken then failwith "simulated usage observer failure" in
    (match Masc.Official_client_oneshot.run_with_images ~on_usage
       ~caller:Masc.Official_client_oneshot.Operator ~images:[]
       ~base_dir:dir ~runtime ~system_prompt:"" ~prompt:"Judge this." () with
     | Error (Masc.Official_client_oneshot.Claude_failure
                (Runtime_claude_error.Quota_blocked _)) -> ()
     | Error error -> failf "quota replaced by %s"
         (Masc.Official_client_oneshot.failure_detail ~runtime_id:a1 error)
     | Ok _ -> fail "a refusal cannot be an answer");
    check (list (triple bool (option int) (option int))) "report only measured spend after the refusal"
      (if measured then [true, Some 9, Some 1] else []) (List.rev !events))
;;

let test_success_observation_precedes_usage_rebind () =
  with_quota_fixture (fun ~dir ~path ~marker ~claude_cli ~load_config ~env:_ ->
    let original = runtime_exn a1 in
    let original_scope = Runtime_instance.quota_scope_of_runtime original in
    seed_claude_answer ~claude_cli ~marker original;
    let replacement_cli = path "replacement-claude" in
    let callbacks = ref 0 in
    let on_usage _ =
      incr callbacks;
      check bool "answer clears original before final usage callback" true
        (Option.is_none (candidate_state original));
      check bool "undated quota clears before final usage callback" false
        (Runtime_quota_window.is_exhausted ~scope:original_scope ~now:(Time_compat.now ()));
      load_config (fixture ~claude_cli:replacement_cli ());
      seed_candidate (runtime_exn a1) in
    (match Masc.Official_client_oneshot.run_with_images ~on_usage
       ~caller:Masc.Official_client_oneshot.Operator ~images:[]
       ~base_dir:dir ~runtime:original ~system_prompt:"" ~prompt:"Judge this." () with
     | Ok _ -> ()
     | Error error -> failf "original adapter failed: %s"
         (Masc.Official_client_oneshot.failure_detail ~runtime_id:a1 error));
    check int "final usage observed once" 1 !callbacks;
    check bool "callback replacement keeps its own standing" true
      (Option.is_some (candidate_state (runtime_exn a1)));
    check bool "old candidate stays cleared" true (Option.is_none (candidate_state original)))
;;

let test_catalog_reload_does_not_move_inflight_quota () =
  with_quota_fixture (fun ~dir ~path ~marker ~claude_cli ~load_config ~env ->
    let account = scope a1 in
    let ready = path "ready" and proceed = path "proceed" in
    (* The process has consumed the request before the catalog is replaced.
       The handshake releases its result only after the reload completed. *)
    let body = Printf.sprintf "touch %s\nwhile [ ! -f %s ]; do sleep 0.01; done\n%s"
      (shell_quote ready) (shell_quote proceed) (rejection ()) in
    write_file ~path:claude_cli ~perm:0o700 (claude_script ~marker ~body);
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
      Eio.Fiber.both
        (fun () ->
          match walk_real ~env ~dir [a1] with
          | Error [Cli_oneshot.Execution_failed _] -> ()
          | _ -> fail "in-flight adapter must report its quota rejection")
        (fun () ->
          let rec await_ready () =
            if not (Sys.file_exists ready) then (
              Eio.Time.sleep (Eio.Stdenv.clock env) 0.01;
              await_ready ())
          in
          await_ready ();
          load_config {|
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "stub-http", model = "gpt-5.4" }]
[providers.stub-http]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"
[runtime.services.stub-http.models."gpt-5.4"]
max-context = 200000
tools-support = true
|};
          write_file ~path:proceed ~perm:0o600 ""));
    check bool "removed runtime cannot be resolved after reload" true
      (Option.is_none (Runtime.get_runtime_by_id a1));
    check bool "in-flight quota still belongs to captured account" true
      (Runtime_quota_window.is_exhausted ~scope:account ~now:(Time_compat.now ())))
;;

let test_claude_code_holds_the_output_schema_channel () =
  let schema : Yojson.Safe.t = `Assoc [ "type", `String "object" ] in
  check
    (option string)
    "Claude_code_runtime passes ?output_schema channel"
    (Some (Yojson.Safe.to_string schema))
    (Cli_oneshot.output_schema_for_api_format Runtime_schema.Claude_code_runtime schema
     |> Option.map Yojson.Safe.to_string)
;;

(* #41906: agy keeps the first 192,000 bytes of the step around one message
   and drops the rest without refusing. The ACP client refuses such a
   message before sending it. The refusal is about the message, not the
   account: the walk goes on to the next slot and the slot is not rested. *)
let test_a_message_the_client_would_cut_moves_the_walk_on_without_a_rest () =
  let over : Runtime_acp_driver.message_over_limit =
    { message_bytes = Runtime_acp_driver.antigravity_message_max_bytes + 1
    ; max_bytes = Runtime_acp_driver.antigravity_message_max_bytes
    }
  in
  let acp_over = Masc.Official_client_oneshot.Acp_failure
      (Runtime_acp_error.Message_over_client_limit over)
  in
  let failure = Cli_oneshot.Execution_failed { runtime_id = "agy.gemini"; cause = acp_over } in
  check bool "the refusal does not rest the slot" false
    (Cli_oneshot.refused_for_binding_rest failure);
  let now = Time_compat.now () in
  check bool "the refusal leaves no standing" true
    (Option.is_none
       (Masc.Official_client_oneshot.For_testing.acp_standing_of_error ~now
          (Runtime_acp_error.Message_over_client_limit over)));
  with_runtime (fun () ->
    Eio_main.run @@ fun env ->
    let calls = ref 0 in
    let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
      incr calls;
      Error acp_over
    in
    match walk ~runner ~env ~base_dir:"/tmp" [ official_client_runtime; "nope.not-configured" ] with
    | Ok _ -> fail "a refused message produced an answer"
    | Error
        [ Cli_oneshot.Execution_failed { runtime_id; cause }
        ; Cli_oneshot.Unknown_runtime { runtime_id = next_id }
        ] ->
      check string "the refusing slot" official_client_runtime runtime_id;
      check bool "the refusal is kept" true (cause = acp_over);
      check string "the walk reached the next slot" "nope.not-configured" next_id;
      check int "the runner ran once" 1 !calls
    | Error failures ->
      failf "expected the refusal then the next slot, got %s"
        (String.concat "; " (List.map Cli_oneshot.failure_to_string failures)))
;;

let test_codex_session_budget_and_acp_quota_refusal () =
  let mk_exec runtime_id cause =
    Cli_oneshot.Execution_failed { runtime_id; cause }
  in
  let codex_session_budget =
    mk_exec "codex.gpt-5-6"
      (Masc.Official_client_oneshot.Codex_failure
         (Runtime_codex_error.Turn_failed
            { detail = "session budget exceeded"
            ; codex_error_info =
                Some Runtime_codex_error.Codex_error_info.Session_budget_exceeded
            ; tool_effect_attempted = false; response_emitted = false
            }))
  in
  let codex_usage_limit =
    mk_exec "codex.gpt-5-6"
      (Masc.Official_client_oneshot.Codex_failure
         (Runtime_codex_error.Turn_failed
            { detail = "usage limit exceeded"
            ; codex_error_info =
                Some Runtime_codex_error.Codex_error_info.Usage_limit_exceeded
            ; tool_effect_attempted = false; response_emitted = false
            }))
  in
  let acp runtime ?(code = -32000) ?data message =
    mk_exec runtime (Masc.Official_client_oneshot.Acp_failure
      (Runtime_acp_error.rpc_error ~method_name:"session/prompt" ~code ~message ~data))
  in
  let provider_code value = `Assoc [ "code", `String value ] in
  let acp_quota = acp "kimi_acp.k3" ~data:(provider_code "exceeded_current_quota_error") "quota" in
  let acp_rate = acp "vibe_acp.mistral" ~code:429 "Too Many Requests" in
  let acp_other = acp "vibe_acp.mistral" ~code:(-32603) "prior error: exceeded_current_quota_error" in
  check bool "Codex Session_budget_exceeded rests binding" true
    (Cli_oneshot.refused_for_binding_rest codex_session_budget);
  check bool "Codex Usage_limit_exceeded rests binding" true
    (Cli_oneshot.refused_for_binding_rest codex_usage_limit);
  check bool "ACP quota Rpc_error rests binding" true
    (Cli_oneshot.refused_for_binding_rest acp_quota);
  check bool "ACP 429 Rpc_error rests binding" true
    (Cli_oneshot.refused_for_binding_rest acp_rate);
  check bool "ACP ordinary Rpc_error does not rest binding" false
    (Cli_oneshot.refused_for_binding_rest acp_other);
  (* Precedence regression (#354 P1 #1): TPM/quota messages carrying overflow substrings
     rest the binding. *)
  let acp_tpm_large =
    acp "vibe_acp.mistral" ~code:429 "Rate limit reached on tokens per min (TPM): Request too large for TPM limit"
  in
  let acp_quota_max =
    acp "kimi_acp.k3" ~data:(provider_code "quota_exceeded") "usage exceeds the maximum allowed"
  in
  check bool "ACP 429 TPM 'Request too large' rests binding" true
    (Cli_oneshot.refused_for_binding_rest acp_tpm_large);
  check bool "ACP quota 'exceeds the maximum' rests binding" true
    (Cli_oneshot.refused_for_binding_rest acp_quota_max)
;;

let () =
  Alcotest.run
    "keeper_lane_cli_oneshot"
    [ ( "admission",
        [ test_case "a new memory lane waits for one turn of the busy lane"
            `Quick test_background_lane_turns ] )
    ; ( "refusals and holds"
      , [ test_case
            "Codex Session_budget_exceeded and ACP/Antigravity quota refusal"
            `Quick
            test_codex_session_budget_and_acp_quota_refusal
        ; test_case
            "a message the client would cut moves the walk on without a rest"
            `Quick
            test_a_message_the_client_would_cut_moves_the_walk_on_without_a_rest
        ; test_case
            "a lane whose only slot is held calls no runner"
            `Quick
            test_a_held_only_slot_calls_no_runner
        ] )
    ; ( "quota across real adapters",
        [ test_case "the exact walker leaves the client's typed quota intact" `Quick
            test_official_client_is_the_only_standing_writer
        ; test_case "ACP records the answer before one final usage callback" `Quick
            test_acp_final_usage_sees_the_answer_once
        ; test_case "new and prior rejection order account siblings" `Quick test_real_quota_reorders_siblings_and_next_walk
        ; test_case "absolute reset and transport success before JSON parsing" `Quick test_provider_reset_and_success_before_json_validation
        ; test_case "a stated reset holds the sibling before its dispatch" `Quick test_a_stated_reset_holds_the_sibling_before_its_dispatch
        ; test_case "Codex usage limit is read by the next walk" `Quick test_codex_usage_limit_is_read_by_the_next_walk
        ; test_case "preseeded rate orders actual CLI dispatch" `Quick test_preseeded_rate_dispatches_other_cli_candidate
        ; test_case "typed rate crosses walks without account quota" `Quick test_real_rate_is_candidate_only_across_walks
        ; test_case "dispatch observer retains original runtime" `Quick test_dispatch_observer_keeps_actual_runtime
        ; test_case "rate observation keeps dispatch snapshot" `Quick test_rate_observation_stays_on_dispatch_snapshot
        ; test_case "Codex rate observation before reap" `Quick test_codex_refusal_before_reap
        ; test_case "Claude success and usage before reap" `Quick
            (test_claude_answer_before_reap ~interrupt:false)
        ; test_case "Claude result survives a final-usage interrupt" `Quick
            (test_claude_answer_before_reap ~interrupt:true)
        ; test_case "Claude quota preserves measured spend" `Quick
            (test_claude_refusal_usage ~measured:true ~broken:false)
        ; test_case "Claude quota survives a usage observer failure" `Quick
            (test_claude_refusal_usage ~measured:true ~broken:true)
        ; test_case "Claude quota without a measured model" `Quick
            (test_claude_refusal_usage ~measured:false ~broken:false)
        ; test_case "success clears before usage rebind" `Quick test_success_observation_precedes_usage_rebind
        ; test_case "success clears before JSON rejection" `Quick test_success_observation_precedes_json
        ; test_case "catalog reload keeps in-flight scope" `Quick test_catalog_reload_does_not_move_inflight_quota ])
    ; ( "cli one-shot"
      , [ test_case
            "non-official ids are refused before the runner"
            `Quick
            test_non_official_ids_are_refused_before_the_runner
        ; test_case
            "prompt carries the exact Agent Core schema sentence"
            `Quick
            test_prompt_carries_the_exact_agent_core_schema_sentence
        ; test_case
            "the runner preserves an already compatible schema"
            `Quick
            test_the_runner_receives_the_callers_own_schema
        ; test_case
            "Claude Code holds the output schema channel"
            `Quick
            test_claude_code_holds_the_output_schema_channel
        ; test_case
            "the prompt keeps its instruction alongside the schema"
            `Quick
            test_the_prompt_keeps_its_instruction_alongside_the_schema
        ; test_case
            "every official slot keeps the Agent Core sentence"
            `Quick
            test_every_official_slot_keeps_the_agent_core_sentence
        ; test_case "World citations survive the CLI schema channels" `Quick test_world_cli_citations
        ; test_case "CLI clients carry supported search constraints" `Quick test_cli_search_choices
        ; test_case
            "a fenced answer is invalid output, not repaired"
            `Quick
            test_a_fenced_answer_is_invalid_output_not_repaired
        ; test_case "observer preserves rejected raw outputs with actual slots" `Quick test_observer_retains_rejected_raw_output
        ; test_case
            "walk advances and keeps every failure in order"
            `Quick
            test_walk_advances_and_keeps_every_failure_in_order
        ; test_case
            "walk exhaustion returns every failure"
            `Quick
            test_walk_exhaustion_returns_every_failure
        ; test_case
            "an empty walk is an empty error"
            `Quick
            test_an_empty_walk_is_an_empty_error
        ] )
    ]
;;
