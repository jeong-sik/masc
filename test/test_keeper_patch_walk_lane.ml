(** One patch walk over a real runtime lane. The declared lookup
    reaches the model that answers, a candidate that cannot carry it is passed
    over, and the walk ends as [runtime_refused] only when every candidate
    refused it. A model that reaches its output limit ends the walk as
    [model_stopped]. A reviewer on a real lane that records its
    verdict and closes its turn with nothing said passed the draft, and one
    that failed after its verdict is not followed by another candidate. A
    reviewer whose lane is Claude Code or Codex starts that client with its
    verdict tool. The providers are loopback HTTP fixtures. The official
    clients are scripts: Claude Code leaves a mark when it starts and exits,
    Codex calls the verdict tool and closes its turn. *)

open Alcotest
open Masc

module Fixture = Exact_output_fixture
module Laws = Patch_walk_laws
module Run = Keeper_patch_walk_run

let answer = {|{"answer":"accepted"}|}

let rate_limited =
  {|{"error":{"type":"rate_limit_error","message":"fixture is busy"}}|}
;;

(* A reviewer's first answer: one call of the verdict tool, a pass. *)
let verdict_call =
  {|{"id":"verdict-call","model":"fixture","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"verdict-call-1","type":"function","function":{"name":"patch_walk_verdict","arguments":"{\"verdict\":\"pass\"}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
;;

(* An answer the model did not finish: it reached its output limit. *)
let out_of_output =
  {|{"id":"long-answer","model":"fixture","choices":[{"index":0,"message":{"role":"assistant","content":"The first half of"},"finish_reason":"length"}],"usage":{"prompt_tokens":1,"completion_tokens":128,"total_tokens":129}}|}
;;

(* The reviewer's next answer: the turn closed, with no content. *)
let nothing_said =
  {|{"id":"nothing-said","model":"fixture","choices":[{"index":0,"message":{"role":"assistant","content":""},"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":0,"total_tokens":1}}|}
;;

(* A Codex that passes the draft it is given. It writes down what each
   [thread/start] asked and whether a turn followed. [isolates] is whether it
   knows how to hold a thread to the caller's tools: one that does not ignores
   the request and answers as it always did. *)
let codex_client ~asked ~isolates =
  Printf.sprintf
    {|#!/usr/bin/env -S python3 -B
import json, os, sys
if '--masc-warmup' in sys.argv:
    sys.exit(0)
def emit(value):
    print(json.dumps(value), flush=True)
def note(value):
    with open(%S, 'a') as out:
        out.write(json.dumps(value) + '\n')
def in_turn(**params):
    return {'threadId': 'review-thread', 'turnId': 'review-turn', **params}
for line in sys.stdin:
    message = json.loads(line)
    method, ident = message.get('method'), message.get('id')
    if method == 'initialize':
        emit({'id': ident, 'result': {'userAgent': 'fixture/0.147.0', 'codexHome': '/tmp/codex', 'platformFamily': 'unix', 'platformOs': 'linux'}})
    elif method == 'account/read':
        emit({'id': ident, 'result': {'account': {'type': 'chatgpt', 'email': 'fixture@example.test', 'planType': 'pro'}, 'requiresOpenaiAuth': True}})
    elif method == 'thread/start':
        note({'home': os.path.realpath(os.environ['CODEX_HOME']), 'isolated': message['params'].get('isolatedDynamicTools', False)})
        applied = {'isolatedDynamicTools': True} if %s else {}
        emit({'id': ident, 'result': {'thread': {'id': 'review-thread'}, 'model': 'tool-fixture', **applied}})
    elif method == 'thread/inject_items':
        emit({'id': ident, 'result': {}})
    elif method == 'turn/start':
        note({'turn': True})
        emit({'id': ident, 'result': {'turn': {'id': 'review-turn'}}})
        emit({'id': 'verdict', 'method': 'item/tool/call', 'params': in_turn(callId='verdict', tool='patch_walk_verdict', namespace=None, arguments={'verdict': 'pass'})})
    elif ident == 'verdict':
        item = {'type': 'agentMessage', 'id': 'closing', 'text': 'passed', 'phase': 'final_answer'}
        emit({'method': 'item/completed', 'params': in_turn(completedAtMs=1, item=item)})
        emit({'method': 'turn/completed', 'params': {'threadId': 'review-thread', 'turn': {'id': 'review-turn', 'items': [item], 'status': 'completed'}}})
|}
    asked
    (if isolates then "True" else "False")
;;

let server_down = {|{"error":{"type":"server_error","message":"fixture is down"}}|}

let write path text = Out_channel.with_open_bin path (fun output -> output_string output text)

let slug text =
  match Patchbay_first_class.validate_slug text with
  | Ok slug -> slug
  | Error detail -> failf "slug %S refused: %s" text detail
;;

let walk =
  { Patchbay_walks.id = slug "lookup"
  ; keeper = "walk-host"
  ; tools = [ Laws.Web_search ]
  ; memory = Laws.Memory_none
  ; sites = []
  ; runtime = None
  ; review = None
  ; instructions = "WALK INSTRUCTIONS"
  }
;;

let checker =
  { Patchbay_walks.id = slug "checker"
  ; keeper = "check-host"
  ; tools = []
  ; memory = Laws.Memory_none
  ; sites = []
  ; runtime = None
  ; review = None
  ; instructions = "REVIEW INSTRUCTIONS"
  }
;;

(* The review message reads its wording from config/prompts. *)
let load_shipped_prompts () =
  let prompt_dir =
    Filename.concat
      (match Sys.getenv_opt "DUNE_SOURCEROOT" with
       | Some root -> root
       | None -> Sys.getcwd ())
      "config/prompts"
  in
  Prompt_registry.set_markdown_dir prompt_dir;
  Prompt_registry.load_prompts_from_directory prompt_dir
;;

let outcome_label (outcome : Run.outcome) =
  match (outcome :> (string, float) Laws.outcome) with
  | Laws.Answered text -> "answered " ^ text
  | Laws.Failed Laws.Runtime_refused -> "failed runtime_refused"
  | Laws.Failed Laws.Walk_error -> "failed walk_error"
  | Laws.Answered_reviewed text -> "answered_reviewed " ^ text
  | Laws.Blocked (_ : Laws.block_reason) -> "blocked"
  | Laws.Failed Laws.Review_runtime_refused -> "failed review_runtime_refused"
  | Laws.Failed Laws.Review_error -> "failed review_error"
  | Laws.Failed Laws.Review_no_verdict -> "failed review_no_verdict"
  | Laws.Failed Laws.Review_many_verdicts -> "failed review_many_verdicts"
  | Laws.Failed (Laws.Input_too_large (_ : Laws.size_refusal)) -> "failed input_too_large"
  | Laws.Failed (Laws.Provider_held until) -> Printf.sprintf "failed provider_held %.0f" until
  | Laws.Failed (Laws.Model_stopped Laws.Stop_output_limit) -> "failed model_stopped output_limit"
  | Laws.Failed (Laws.Model_stopped (Laws.Stop_withheld | Laws.Stop_repeating)) ->
    "failed model_stopped"
;;

let server_toml (account, endpoint) =
  Printf.sprintf
    {|[providers.%s]
protocol = "openai-compatible-http"
endpoint = %S
[runtime.services.%s.models.tool-fixture]
max-context = 200000
tools-support = true
streaming = false
|}
    account
    endpoint
    account
;;

let runtime_toml ~servers ~codex ~old_codex ~claude =
  String.concat "" (List.map server_toml servers)
  ^ Printf.sprintf
      {|[providers.codex]
protocol = "codex-app-server"
command = %S
[providers.old_codex]
protocol = "codex-app-server"
command = %S
[providers.claude]
protocol = "claude-code"
command = %S
[runtime]
default = "answers"
[runtime.orders.answers]
steps = [{ service = "good", model = "tool-fixture" }]
[runtime.orders.runs_out]
steps = [{ service = "long", model = "tool-fixture" }]
[runtime.orders.judges]
steps = [{ service = "judge", model = "tool-fixture" }]
[runtime.orders.cut_then_spare]
steps = [
  { service = "cut", model = "tool-fixture" },
  { service = "spare", model = "tool-fixture" },
]
[runtime.orders.claude_judges]
steps = [{ service = "claude-code", model = "tool-fixture" }]
[runtime.orders.codex_judges]
steps = [{ service = "codex", model = "tool-fixture" }]
[runtime.services.codex]
accounts = ["codex"]
[runtime.services.codex.models.tool-fixture]
max-context = 200000
[runtime.services.claude-code.models.tool-fixture]
max-context = 200000
[runtime.orders.refuses]
steps = [{ service = "codex", model = "tool-fixture", accounts = ["old_codex"] }]
[runtime.orders.refuses_then_answers]
steps = [
  { service = "codex", model = "tool-fixture", accounts = ["old_codex"] },
  { service = "good", model = "tool-fixture" },
]
[runtime.orders.busy_then_refuses]
steps = [
  { service = "busy", model = "tool-fixture" },
  { service = "codex", model = "tool-fixture", accounts = ["old_codex"] },
]
[runtime.orders.waits_and_refuses]
steps = [
  { service = "waiting", model = "tool-fixture" },
  { service = "codex", model = "tool-fixture", accounts = ["old_codex"] },
]
[runtime.orders.old_codex_then_judge]
steps = [
  { service = "codex", model = "tool-fixture", accounts = ["old_codex"] },
  { service = "judge", model = "tool-fixture" },
]
|}
      codex
      old_codex
      claude
;;

let model_row provider =
  Printf.sprintf
    "[[models]]\nmodel_id=\"tool-fixture\"\nprovider_name=%S\nbase=\"openai_chat\"\n\
     max_context_tokens=200000\nmax_output_tokens=128\nsupports_tools=true\n\
     supports_native_streaming=false\n"
    provider
;;

type lanes =
  { outcome_on : string -> string  (** Runs the walk on that lane. *)
  ; reviewed_on : string -> string
      (** Runs the walk on the lane that answers, and its review on that
          lane. *)
  ; spare : Fixture.test_server
  ; good : Fixture.test_server
  ; busy : Fixture.test_server
  ; waiting : Fixture.test_server
  ; client_started : unit -> bool  (** Claude Code's script ran. *)
  ; codex_account : string  (** The home that holds Codex's login. *)
  ; codex_asked : unit -> Yojson.Safe.t list
      (** What each Codex was asked: a thread, with its home and whether it is
          to be isolated, or a turn. *)
  }

let with_lanes f =
  let root = Filename.temp_dir "patch-walk-lane-" "" in
  let runtimes = Runtime_config_commit.For_testing.snapshot () in
  let catalog = Llm_provider.Catalog_snapshot.current () in
  Runtime_quota_window.reset_for_testing ();
  Fun.protect
    ~finally:(fun () ->
      Runtime_quota_window.reset_for_testing ();
      Runtime_config_commit.For_testing.restore runtimes;
      Llm_provider.Catalog_snapshot.publish catalog;
      Fs_compat.remove_tree root)
    (fun () ->
       (* Claude Code runs in a folder under the user's MASC config directory,
          and a test may not write under the real HOME. *)
       Masc_test_deps.with_process_env "XDG_CONFIG_HOME" (Some (Filename.concat root "config"))
       @@ fun () ->
       let codex_account = Filename.concat root "codex-account" in
       Unix.mkdir codex_account 0o700;
       Masc_test_deps.with_process_env "CODEX_HOME" (Some codex_account)
       @@ fun () ->
       Eio_main.run (fun env ->
         Eio.Switch.run (fun sw ->
           Masc_test_deps.init_eio_clock ~sw env;
           Eio_context.set_env env;
           Eio_context.with_test_env
             ~net:(Eio.Stdenv.net env)
             ~clock:(Eio.Stdenv.clock env)
             ~mono_clock:(Eio.Stdenv.mono_clock env)
             ~sw
             (fun () ->
                let server = Fixture.start_server ~sw ~net:env#net ~clock:env#clock in
                let answering () =
                  server
                    (Fixture.Reply (Fixture.openai_response (Yojson.Safe.from_string answer)))
                in
                let good = answering () in
                let waiting = answering () in
                let busy =
                  server (Fixture.Reply_with (fun _ _ -> `Too_many_requests, rate_limited))
                in
                let judge = server (Fixture.Replies [ verdict_call; nothing_said ]) in
                let cut =
                  server
                    (Fixture.Reply_with
                       (fun index _ ->
                          if index = 0
                          then `OK, verdict_call
                          else `Internal_server_error, server_down))
                in
                let spare = server (Fixture.Replies [ verdict_call; nothing_said ]) in
                let long = server (Fixture.Reply out_of_output) in
                let mark = Filename.concat root "client-started" in
                let client = Filename.concat root "client" in
                write client (Printf.sprintf "#!/bin/sh\ntouch %s\nexit 99\n" (Filename.quote mark));
                Unix.chmod client 0o700;
                let asked = Filename.concat root "codex-asked.jsonl" in
                write asked "";
                let codex_script name ~isolates =
                  let path = Filename.concat root name in
                  write path (codex_client ~asked ~isolates);
                  Unix.chmod path 0o700;
                  path
                in
                let codex = codex_script "codex" ~isolates:true in
                let old_codex = codex_script "old-codex" ~isolates:false in
                let models = Filename.concat root "models.toml" in
                write models
                  (String.concat
                     ""
                     (List.map
                        model_row
                        [ "good"; "busy"; "waiting"; "judge"; "cut"; "spare"; "long"; "codex"
                        ; "old_codex"; "claude" ]));
                (match Llm_provider.Model_catalog.load_file models with
                 | Error detail -> fail detail
                 | Ok loaded ->
                   Llm_provider.Catalog_snapshot.publish
                     (Masc_test_deps.admit_catalogs ~models:(Some loaded)));
                let config_path = Filename.concat root "runtime.toml" in
                write config_path
                  (runtime_toml ~codex ~old_codex ~claude:client
                     ~servers:
                       [ "good", good.base_url
                       ; "busy", busy.base_url
                       ; "waiting", waiting.base_url
                       ; "judge", judge.base_url
                       ; "cut", cut.base_url
                       ; "spare", spare.base_url
                       ; "long", long.base_url
                       ]);
                (match Runtime.init_default_degraded_report ~config_path with
                 | Ok () -> ()
                 | Error error -> fail error);
                let base_path = Filename.concat root "workspace" in
                Unix.mkdir base_path 0o700;
                let pool = Run.For_testing.pool ~max_concurrent:1 in
                let outcome_on runtime_id =
                  let host () =
                    Run.For_testing.host ~name:"walk-host" ~runtime_id ~persona:"HOST PERSONA"
                      ~keeper_always_allow:false
                  in
                  let finished =
                    Run.For_testing.run ~pool ~base_path ~config_dir:None ~patch_id:"patch-a" ~host
                      walk ~event:"EVENT TEXT" ~record_tool_call:ignore
                  in
                  check bool "the run's base was removed" true (Result.is_ok finished.Run.cleanup);
                  outcome_label finished.Run.outcome
                in
                let reviewed_on runtime_id =
                  let host () =
                    Run.For_testing.host ~name:"walk-host" ~runtime_id:"answers"
                      ~persona:"HOST PERSONA" ~keeper_always_allow:false
                  in
                  let reviewer_host () =
                    Run.For_testing.host ~name:"check-host" ~runtime_id ~persona:"CHECK PERSONA"
                      ~keeper_always_allow:false
                  in
                  let finished =
                    Run.For_testing.run
                      ~reviewer:{ Run.walk = checker; memory = None }
                      ~reviewer_host ~pool ~base_path ~config_dir:None ~patch_id:"patch-a" ~host
                      { walk with review = Some checker.id }
                      ~event:"EVENT TEXT" ~record_tool_call:ignore
                  in
                  check bool "both run bases were removed" true
                    (Result.is_ok finished.Run.cleanup);
                  outcome_label finished.Run.outcome
                in
                f
                  { outcome_on; reviewed_on; spare; good; busy; waiting
                  ; client_started = (fun () -> Sys.file_exists mark)
                  ; codex_account = Unix.realpath codex_account
                  ; codex_asked =
                      (fun () ->
                        List.map Yojson.Safe.from_string
                          (In_channel.with_open_bin asked In_channel.input_lines))
                  }))))
;;

let isolated_thread lanes =
  `Assoc [ "home", `String lanes.codex_account; "isolated", `Bool true ]
;;

let asked_label = list (testable Yojson.Safe.pp Yojson.Safe.equal)

(* A client that keeps its own tools gets no turn. The provider after it gets
   the search and nothing else, without the parameters that open result
   pages. *)
let test_the_declared_search_reaches_the_model_that_answers () =
  with_lanes (fun lanes ->
    check string "the second candidate answered" ("answered " ^ answer)
      (lanes.outcome_on "refuses_then_answers");
    check asked_label "the passed-over client was sent no turn" [ isolated_thread lanes ]
      (lanes.codex_asked ());
    match Fixture.request_bodies lanes.good with
    | [ body ] ->
      let open Yojson.Safe.Util in
      let body = Yojson.Safe.from_string body in
      (match to_list (member "tools" body) with
       | [ tool ] ->
         let tool = member "function" tool in
         check string "the walk's search" "masc_web_search" (to_string (member "name" tool));
         check (list string) "takes a query and a limit, nothing that opens pages"
           [ "limit"; "query" ]
           (List.sort String.compare (keys (member "properties" (member "parameters" tool))))
       | tools -> failf "expected one tool, the request carried %d" (List.length tools));
      let sent = Yojson.Safe.to_string (member "messages" body) in
      List.iter
        (fun part ->
           check bool (part ^ " was sent") true (Astring.String.is_infix ~affix:part sent))
        [ "WALK INSTRUCTIONS"; "HOST PERSONA"; "EVENT TEXT" ]
    | bodies -> failf "expected one request, got %d" (List.length bodies))
;;

let test_a_lane_that_refuses_throughout_is_refused () =
  with_lanes (fun lanes ->
    check string "its one candidate refused" "failed runtime_refused" (lanes.outcome_on "refuses");
    check asked_label "a thread was asked for and no turn was sent" [ isolated_thread lanes ]
      (lanes.codex_asked ()))
;;

(* The provider says why the answer is cut, and the walk carries it on. *)
let test_an_answer_cut_at_the_output_limit_says_so () =
  with_lanes (fun lanes ->
    check string "the half answer is no answer" "failed model_stopped output_limit"
      (lanes.outcome_on "runs_out"))
;;

(* The last candidate refuses in both, and its error is the one the lane
   returns. *)
let test_a_busy_or_waiting_candidate_is_not_a_refusal () =
  with_lanes (fun lanes ->
    check string "a rate limit before the refusal" "failed walk_error"
      (lanes.outcome_on "busy_then_refuses");
    check bool "the busy provider was asked" true (Fixture.post_count lanes.busy > 0);
    let waiting =
      match Runtime.get_runtime_by_id "waiting.tool-fixture" with
      | Some runtime -> Runtime_instance.quota_scope_of_runtime runtime
      | None -> fail "the waiting runtime is not loaded"
    in
    let resets_at = Unix.gettimeofday () +. 3600.0 in
    Runtime_quota_window.note_exhausted ~scope:waiting
      ~source:Runtime_quota_window.Provider_quota_refused ~resets_at;
    check string "a candidate inside its provider's stated wait"
      (Printf.sprintf "failed provider_held %.0f" resets_at)
      (lanes.outcome_on "waits_and_refuses");
    check int "the waiting provider was not asked" 0 (Fixture.post_count lanes.waiting))
;;

(* The model calls the verdict tool, reads its result and closes the turn
   with no content. The run reports that empty turn as a failure; the review
   reads it as the turn's end, and the pass stands. *)
let test_a_reviewer_that_passes_and_says_nothing_passed () =
  load_shipped_prompts ();
  with_lanes (fun lanes ->
    check string "the draft was passed" ("answered_reviewed " ^ answer)
      (lanes.reviewed_on "judges"))
;;

(* The first candidate records a pass and then fails. The lane ends there:
   the candidate after it is not asked, so no later run stands beside the
   pass of one that did not end. *)
let test_a_reviewer_that_failed_after_its_verdict_is_not_followed () =
  load_shipped_prompts ();
  with_lanes (fun lanes ->
    check string "the review failed" "failed review_error" (lanes.reviewed_on "cut_then_spare");
    check int "the next candidate was not asked" 0 (Fixture.post_count lanes.spare))
;;

(* Claude Code checks the reviewer's verdict tool before it starts its
   client. The script here exits at once, so the review fails either way; that
   the client started says the tool was taken. *)
let test_a_claude_code_reviewer_starts_with_its_verdict_tool () =
  load_shipped_prompts ();
  with_lanes (fun lanes ->
    check string "the script gave no verdict" "failed review_error"
      (lanes.reviewed_on "claude_judges");
    check bool "the client started" true (lanes.client_started ()))
;;

(* Codex reviews in the account's own home, on a thread it is asked to hold to
   MASC's tools. *)
let test_a_codex_reviewer_passes_on_an_isolated_thread () =
  load_shipped_prompts ();
  with_lanes (fun lanes ->
    check string "the draft was passed" ("answered_reviewed " ^ answer)
      (lanes.reviewed_on "codex_judges");
    check asked_label "one isolated thread and one turn"
      [ isolated_thread lanes; `Assoc [ "turn", `Bool true ] ]
      (lanes.codex_asked ()))
;;

(* A Codex that cannot hold the thread to MASC's tools gets no turn, and the
   candidate after it reviews. *)
let test_a_codex_that_keeps_its_own_tools_is_passed_over () =
  load_shipped_prompts ();
  with_lanes (fun lanes ->
    check string "the next candidate passed the draft" ("answered_reviewed " ^ answer)
      (lanes.reviewed_on "old_codex_then_judge");
    check asked_label "a thread was asked for and no turn was sent" [ isolated_thread lanes ]
      (lanes.codex_asked ()))
;;

let () =
  run "keeper_patch_walk_lane"
    [ ( "lane"
      , [ test_case "the declared search reaches the model that answers" `Quick
            test_the_declared_search_reaches_the_model_that_answers
        ; test_case "a lane that refuses throughout is refused" `Quick
            test_a_lane_that_refuses_throughout_is_refused
        ; test_case "an answer cut at the output limit says so" `Quick
            test_an_answer_cut_at_the_output_limit_says_so
        ; test_case "a busy or waiting candidate is not a refusal" `Quick
            test_a_busy_or_waiting_candidate_is_not_a_refusal
        ] )
    ; ( "review"
      , [ test_case "a reviewer that passes and says nothing passed" `Quick
            test_a_reviewer_that_passes_and_says_nothing_passed
        ; test_case "a reviewer that failed after its verdict is not followed" `Quick
            test_a_reviewer_that_failed_after_its_verdict_is_not_followed
        ; test_case "a Claude Code reviewer starts with its verdict tool" `Quick
            test_a_claude_code_reviewer_starts_with_its_verdict_tool
        ; test_case "a Codex reviewer passes on an isolated thread" `Quick
            test_a_codex_reviewer_passes_on_an_isolated_thread
        ; test_case "a Codex that keeps its own tools is passed over" `Quick
            test_a_codex_that_keeps_its_own_tools_is_passed_over
        ] )
    ]
;;
