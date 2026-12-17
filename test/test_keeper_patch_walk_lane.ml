(** One patch walk over a real runtime lane (RFC
    a-patch-cable-runs-a-named-keeper-walk §3.3, §3.4): the declared lookup
    reaches the model that answers, a candidate that cannot carry it is passed
    over, and the walk ends as [runtime_refused] only when every candidate
    refused it. The providers are loopback HTTP fixtures. The official clients
    are scripts that leave a mark when they start, and none may start. *)

open Alcotest
open Masc

module Fixture = Exact_output_fixture
module Laws = Patch_walk_laws
module Run = Keeper_patch_walk_run

let answer = {|{"answer":"accepted"}|}

let rate_limited =
  {|{"error":{"type":"rate_limit_error","message":"fixture is busy"}}|}
;;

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
  ; review = None
  ; instructions = "WALK INSTRUCTIONS"
  }
;;

let outcome_label : string Laws.outcome -> string = function
  | Laws.Answered text -> "answered " ^ text
  | Laws.Failed Laws.Runtime_refused -> "failed runtime_refused"
  | Laws.Failed Laws.Walk_error -> "failed walk_error"
  | Laws.Answered_reviewed (_ : string)
  | Laws.Blocked (_ : Laws.block_reason)
  | Laws.Failed
      ( Laws.Review_runtime_refused | Laws.Review_error | Laws.Review_no_verdict
      | Laws.Review_many_verdicts ) -> "reviewed"
;;

let runtime_toml ~good ~busy ~waiting ~client =
  Printf.sprintf
    {|[runtime]
default = "good.sample"
[providers.good]
protocol = "openai-compatible-http"
endpoint = %S
[providers.busy]
protocol = "openai-compatible-http"
endpoint = %S
[providers.waiting]
protocol = "openai-compatible-http"
endpoint = %S
[providers.codex]
protocol = "codex-app-server"
command = %S
[providers.claude]
protocol = "claude-code"
command = %S
[models.sample]
api-name = "tool-fixture"
max-context = 200000
tools-support = true
streaming = false
[models.no_tools]
api-name = "tool-fixture"
max-context = 200000
tools-support = false
[good.sample]
[busy.sample]
[waiting.sample]
[codex.sample]
[claude.no_tools]
[runtime.lanes.answers]
candidates = ["codex.sample", "claude.no_tools", "good.sample"]
[runtime.lanes.refuses]
candidates = ["claude.no_tools", "codex.sample"]
[runtime.lanes.busy_then_refuses]
candidates = ["busy.sample", "codex.sample"]
[runtime.lanes.waits_and_refuses]
candidates = ["waiting.sample", "codex.sample"]
|}
    good
    busy
    waiting
    client
    client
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
  ; good : Fixture.test_server
  ; busy : Fixture.test_server
  ; waiting : Fixture.test_server
  ; client_started : unit -> bool
  }

let with_lanes f =
  let root = Filename.temp_dir "patch-walk-lane-" "" in
  let runtimes = Runtime.For_testing.snapshot () in
  let catalog = Llm_provider.Catalog_snapshot.current () in
  Runtime_quota_window.reset_for_testing ();
  Fun.protect
    ~finally:(fun () ->
      Runtime_quota_window.reset_for_testing ();
      Runtime.For_testing.restore runtimes;
      Llm_provider.Catalog_snapshot.publish catalog;
      Fs_compat.remove_tree root)
    (fun () ->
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
                let mark = Filename.concat root "client-started" in
                let client = Filename.concat root "client" in
                write client (Printf.sprintf "#!/bin/sh\ntouch %s\nexit 99\n" (Filename.quote mark));
                Unix.chmod client 0o700;
                let models = Filename.concat root "models.toml" in
                write models
                  (String.concat "" (List.map model_row [ "good"; "busy"; "waiting"; "codex"; "claude" ]));
                (match Llm_provider.Model_catalog.load_file models with
                 | Error detail -> fail detail
                 | Ok loaded ->
                   Llm_provider.Catalog_snapshot.publish
                     (Masc_test_deps.admit_catalogs ~models:(Some loaded) ~providers:None));
                let config_path = Filename.concat root "runtime.toml" in
                write config_path
                  (runtime_toml ~good:good.base_url ~busy:busy.base_url ~waiting:waiting.base_url
                     ~client);
                (match Runtime.init_default_degraded_report ~config_path with
                 | Ok Runtime.Initialized -> ()
                 | Ok (Runtime.Initialized_degraded _) -> fail "a lane candidate did not load"
                 | Error error -> fail (Runtime.strict_init_error_to_string error));
                let base_path = Filename.concat root "workspace" in
                Unix.mkdir base_path 0o700;
                let pool = Run.For_testing.pool ~max_concurrent:1 in
                let outcome_on runtime_id =
                  let host () =
                    Run.For_testing.host ~name:"walk-host" ~runtime_id ~persona:"HOST PERSONA"
                      ~keeper_always_allow:false
                  in
                  match
                    Run.For_testing.run ~pool ~base_path ~config_dir:None ~patch_id:"patch-a" ~host
                      walk ~event:"EVENT TEXT" ~record_tool_call:ignore
                  with
                  | Ok finished ->
                    check bool "the run's base was removed" true (Result.is_ok finished.Run.cleanup);
                    outcome_label finished.Run.outcome
                  | Error Run.Review_not_run -> fail "a layer 1 walk asked for a review"
                in
                f
                  { outcome_on; good; busy; waiting
                  ; client_started = (fun () -> Sys.file_exists mark)
                  }))))
;;

(* Codex cannot turn its own tools off and the second client's model carries
   no tools, so neither starts. The provider after them gets the search and
   nothing else, without the parameters that open result pages. *)
let test_the_declared_search_reaches_the_model_that_answers () =
  with_lanes (fun lanes ->
    check string "the third candidate answered" ("answered " ^ answer) (lanes.outcome_on "answers");
    check bool "no passed-over client started" false (lanes.client_started ());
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
    check string "every candidate refused" "failed runtime_refused" (lanes.outcome_on "refuses");
    check bool "no client started" false (lanes.client_started ()))
;;

(* The last candidate refuses in both, and its error is the one the lane
   returns. *)
let test_a_busy_or_waiting_candidate_is_not_a_refusal () =
  with_lanes (fun lanes ->
    check string "a rate limit before the refusal" "failed walk_error"
      (lanes.outcome_on "busy_then_refuses");
    check bool "the busy provider was asked" true (Fixture.post_count lanes.busy > 0);
    let waiting =
      match Runtime.get_runtime_by_id "waiting.sample" with
      | Some runtime -> Runtime_instance.quota_scope_of_runtime runtime
      | None -> fail "the waiting runtime is not loaded"
    in
    Runtime_quota_window.note_exhausted ~scope:waiting
      ~source:Runtime_quota_window.Provider_quota_refused
      ~resets_at:(Unix.gettimeofday () +. 3600.0);
    check string "a candidate inside its provider's stated wait" "failed walk_error"
      (lanes.outcome_on "waits_and_refuses");
    check int "the waiting provider was not asked" 0 (Fixture.post_count lanes.waiting))
;;

let () =
  run "keeper_patch_walk_lane"
    [ ( "lane"
      , [ test_case "the declared search reaches the model that answers" `Quick
            test_the_declared_search_reaches_the_model_that_answers
        ; test_case "a lane that refuses throughout is refused" `Quick
            test_a_lane_that_refuses_throughout_is_refused
        ; test_case "a busy or waiting candidate is not a refusal" `Quick
            test_a_busy_or_waiting_candidate_is_not_a_refusal
        ] )
    ]
;;
