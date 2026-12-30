open Alcotest
open Masc
open Test_runtime_codex_app_server_fixture

(* A Keeper's turn names the Keeper as author and committer of the commits
   the app-server makes, over the names the server inherited (#38259). *)
let test_keeper_names_the_git_author_of_the_turn () =
  let keeper =
    match Keeper_id.Keeper_name.of_string "keeper-a" with
    | Ok keeper -> keeper
    | Error detail -> failwith detail
  in
  Masc_test_deps.with_process_env "GIT_AUTHOR_NAME" (Some "operator") (fun () ->
    Masc_test_deps.with_process_env "GIT_COMMITTER_NAME" (Some "operator") (fun () ->
      with_fixture [init_result; account_chatgpt; thread_result; turn_result;
        agent_message_delta; item_completed; turn_completed] (fun fixture ->
        let wrapper = Filename.temp_file "masc-codex-git-author-" ".sh" in
        Fun.protect ~finally:(fun () -> Sys.remove wrapper) (fun () ->
          let output = open_out_bin wrapper in
          output_string output "#!/bin/sh\nset -eu\n";
          output_string output "[ \"${GIT_AUTHOR_NAME-}\" = keeper-a ] || exit 73\n";
          output_string output "[ \"${GIT_COMMITTER_NAME-}\" = keeper-a ] || exit 74\n";
          output_string output ("exec " ^ shell_quote fixture ^ " \"$@\"\n");
          close_out output;
          Unix.chmod wrapper 0o700;
          match
            run_fixture
              ~git_author_environment:
                (Keeper_official_client_host.git_author_environment keeper)
              wrapper
          with
          | Ok _ -> ()
          | Error error -> fail (Runtime_codex_error.error_to_string error)))))
;;

let test_subscription_probe_stops_before_thread () =
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; item_completed
    ; turn_completed
    ]
    (fun path ->
      let outcome =
        Eio_main.run (fun env ->
          let config =
            { (Runtime_codex_config.default_config ()) with
              cli_path = path
            }
          in
          Runtime_codex_account_probe.probe_subscription
            ~mgr:(Eio.Stdenv.process_mgr env)
            ~clock:(Eio.Stdenv.clock env)
            ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
            ~account:(fixture_account ())
            config)
      in
      match outcome with
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok probe ->
        check (option string) "plan" (Some "pro") (match probe.subscription with Runtime_codex_config.Chatgpt { plan_type; _ } -> Some plan_type | _ -> None);
        check (option string) "user agent" (Some "fixture/0.147.0") probe.user_agent)
;;

let effort_page ~request_id ~model ~efforts ?tiers ?cursor () =
  Yojson.Safe.to_string (`Assoc ["id", `Int request_id; "result", `Assoc [
    "data", `List [`Assoc (["id", `String model; "model", `String model;
      "displayName", `String model; "isDefault", `Bool true;
      "defaultReasoningEffort", `String "medium";
      "supportedReasoningEfforts", `List (List.map (fun effort ->
        `Assoc ["reasoningEffort", `String effort; "description", `String effort]) efforts)]
      @ (match tiers with
         | None -> []
         | Some ids ->
           ["serviceTiers", `List (List.map (fun id ->
              `Assoc ["id", `String id; "name", `String id; "description", `String id]) ids)]))];
    "nextCursor", (match cursor with None -> `Null | Some value -> `String value)]])
;;

let test_account_reasoning_effort_admission () =
  List.iter (fun (efforts, requested, expected) ->
    let capture = Filename.temp_file "codex-account-effort-" ".jsonl" in
    Fun.protect ~finally:(fun () -> Sys.remove capture) (fun () ->
      let page = effort_page ~request_id:4 ~model:"gpt-fixture" ~efforts () in
      let resolved = ref None in
      with_fixture ~capture_path:capture ~model_pages:[page] ~model_pages_before_thread:true
        [init_result; account_chatgpt; thread_result;
         {|{"id":5,"result":{"turn":{"id":"turn-1"}}}|}; item_completed; turn_completed]
        (fun path ->
          let outcome = run_fixture ~reasoning_effort:requested
            ~on_reasoning_effort_resolved:(fun ~model ~requested:asked ~effective ->
              check string "resolved model" "gpt-fixture" model;
              check bool "original declaration retained" true (asked = Some requested);
              resolved := effective) path in
          (match outcome with Ok _ -> () | Error error -> fail (Runtime_codex_error.error_to_string error));
          check bool "observer receives exact admitted wire effort" true (!resolved = Some expected);
          let open Yojson.Safe.Util in
          let requests = captured_requests capture in
          check (list string) "metadata before prompt"
            ["initialize";"initialized";"account/read";"model/list";"thread/start";"turn/start"]
            (List.map (fun request -> request |> member "method" |> to_string) requests);
          check bool "hidden selected models included" true
            (List.nth requests 3 |> member "params" |> member "includeHidden" |> to_bool);
          check string "thread pins the admitted account default" "gpt-fixture"
            (List.nth requests 4 |> member "params" |> member "model" |> to_string);
          check string "new model uses account ladder, without catalog" (Llm_provider.Reasoning_effort.to_string expected)
            (List.nth requests 5 |> member "params" |> member "effort" |> to_string))))
    [ ["low";"ultra";"adaptive-v2"], Llm_provider.Reasoning_effort.Ultra, Llm_provider.Reasoning_effort.Ultra
    ; ["max";"high"], Ultra, Max
    ; ["ultra";"high"], Low, High
    ; ["ultra";"high"], Max, High ];
  let capture = Filename.temp_file "codex-paged-effort-" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove capture) (fun () ->
    let pages = [effort_page ~request_id:4 ~model:"another-model" ~efforts:["low"] ~cursor:"next" ();
      effort_page ~request_id:5 ~model:"gpt-fixture" ~efforts:["high";"ultra"] ()] in
    with_fixture ~capture_path:capture ~model_pages:pages ~inject_items:true
      [init_result; account_chatgpt; thread_result; {|{"id":6,"result":{}}|};
       {|{"id":7,"result":{"turn":{"id":"turn-1"}}}|}; item_completed; turn_completed]
      (fun path ->
        let outcome = run_fixture ~reasoning_effort:Llm_provider.Reasoning_effort.Ultra
          ~thread:(Runtime_codex_config.Persistent (Resume {thread_id="thread-1"}))
          ~developer_context:["current account context"] path in
        (match outcome with Ok result -> check bool "resumed successfully" true result.resumed
          | Error error -> fail (Runtime_codex_error.error_to_string error));
        let open Yojson.Safe.Util in
        let requests = captured_requests capture in
        check (list string) "resume effort pages precede context and turn"
          ["initialize";"initialized";"account/read";"thread/resume";"model/list";"model/list";"thread/inject_items";"turn/start"]
          (List.map (fun request -> request |> member "method" |> to_string) requests);
        check (list int) "request IDs advance across pages and context" [4;5;6;7]
          (List.drop 4 requests |> List.map (fun request -> request |> member "id" |> to_int))))
;;

(* A faster answer uses more of the plan. Codex says nothing when it is asked for
   a tier its list does not have, so a turn asks only for one that is there. *)
let test_a_speed_is_asked_of_what_the_account_lists () =
  let open Yojson.Safe.Util in
  let speed_name = Option.map Runtime_speed.to_string in
  let ran ?reasoning_effort ?speed ~model_pages_before_thread page =
    let capture = Filename.temp_file "codex-speed-" ".jsonl" in
    Fun.protect ~finally:(fun () -> Sys.remove capture) (fun () ->
      let told = ref [] in
      with_fixture ~capture_path:capture ~model_pages:[page] ~model_pages_before_thread
        [init_result; account_chatgpt; thread_result;
         {|{"id":5,"result":{"turn":{"id":"turn-1"}}}|}; item_completed; turn_completed]
        (fun path ->
          match run_fixture ?reasoning_effort ?speed
            ~on_speed_resolved:(fun ~model:_ ~asked ~admitted ->
              told := (Runtime_speed.to_string asked, speed_name admitted) :: !told) path with
          | Ok _ -> ()
          | Error error -> fail (Runtime_codex_error.error_to_string error));
      captured_requests capture, !told) in
  let methods requests = List.map (fun request -> request |> member "method" |> to_string) requests in
  let params method_ requests =
    List.find (fun request -> request |> member "method" = `String method_) requests |> member "params" in
  let asked_of_the_turn requests =
    List.iter (fun method_ ->
      check bool "the thread keeps its own speed" true
        (params method_ requests |> member "serviceTier" = `Null)) ["thread/start";"turn/start"];
    params "turn/start" requests |> member "serviceTierForTurn" |> to_string_option in
  let page ?(model = "gpt-fixture") ?tiers () =
    effort_page ~request_id:4 ~model ~efforts:["medium"] ?tiers () in
  let medium = Llm_provider.Reasoning_effort.Medium in
  let told_of = list (pair string (option string)) in
  List.iter (fun (tiers, speed, admitted, sent) ->
    let requests, told =
      ran ~reasoning_effort:medium ~speed ~model_pages_before_thread:true (page ?tiers ()) in
    check (option string) "the tier of the turn" sent (asked_of_the_turn requests);
    check told_of "the caller hears which speed it is"
      [Runtime_speed.to_string speed, speed_name admitted] told)
    Runtime_speed.[ Some ["priority";"ultrafast"], Ultrafast, Some Ultrafast, Some "ultrafast"
    ; Some ["priority";"ultrafast"], Fast, Some Fast, Some "priority"
    ; Some ["priority"], Ultrafast, Some Fast, Some "priority"
    ; Some ["ultrafast"], Fast, None, None
    ; Some [], Ultrafast, None, None
    ; None, Ultrafast, None, None ];
  let every_tier = page ~tiers:["priority";"ultrafast"] () in
  let requests, told = ran ~reasoning_effort:medium ~model_pages_before_thread:true every_tier in
  check (option string) "a turn that asks for no speed sends none" None (asked_of_the_turn requests);
  check told_of "and nobody is told of one" [] told;
  let requests, _ = ran ~speed:Runtime_speed.Fast ~model_pages_before_thread:false every_tier in
  check (list string) "a speed alone reads the list too"
    ["initialize";"initialized";"account/read";"thread/start";"model/list";"turn/start"]
    (methods requests);
  check (option string) "and is asked for" (Some "priority") (asked_of_the_turn requests);
  let requests, told =
    ran ~speed:Runtime_speed.Fast ~model_pages_before_thread:false
      (page ~model:"another-model" ~tiers:["priority"] ()) in
  check (option string) "a model the list does not have is asked for no speed" None
    (asked_of_the_turn requests);
  check told_of "and the caller hears so" ["fast", None] told
;;

let test_reasoning_metadata_refusal_precedes_input () =
  let pages = [
    effort_page ~request_id:4 ~model:"gpt-fixture" ~efforts:[] ();
    effort_page ~request_id:4 ~model:"gpt-fixture" ~efforts:["adaptive-v2"] ();
    effort_page ~request_id:4 ~model:"gpt-fixture" ~efforts:["HIGH";" ultra "] ();
    effort_page ~request_id:4 ~model:"gpt-fixture" ~efforts:["high";"high"] ();
    effort_page ~request_id:4 ~model:"another-model" ~efforts:["ultra"] ();
    {|{"id":4,"result":{"data":[{"id":"fixture","model":"gpt-fixture","displayName":"Fixture","isDefault":true}],"nextCursor":null}}|};
    {|{"id":4,"error":{"code":-32000,"message":"account model metadata unavailable"}}|} ] in
  List.iter (fun page ->
    let capture = Filename.temp_file "codex-refused-effort-" ".jsonl" in
    Fun.protect ~finally:(fun () -> Sys.remove capture) (fun () ->
      let observed = ref false and retained_thread = ref None in
      with_fixture ~capture_path:capture ~model_pages:[page] ~model_pages_before_thread:true
        [init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed]
        (fun path ->
          match run_fixture ~model:"gpt-fixture" ~reasoning_effort:Llm_provider.Reasoning_effort.Ultra
            ~developer_context:["must not be injected"]
            ~on_thread_ready:(fun ~thread_id -> retained_thread := Some thread_id; Ok ())
            ~on_reasoning_effort_resolved:(fun ~model:_ ~requested:_ ~effective:_ -> observed := true)
            ~on_prompt_sent:(fun () -> observed := true) path with
          | Error (Runtime_codex_error.Reasoning_effort_admission_failed _ as error) ->
            check bool "refusal is retryable before dispatch" true
              (Keeper_codex_runtime.For_testing.session_failure_of_client_error error
               = Keeper_official_client_session_store.(Transient Pre_dispatch_failed))
          | Error error -> fail (Runtime_codex_error.error_to_string error)
          | Ok _ -> fail "unsupported effort was sent");
      check bool "no admission or prompt observation" false !observed;
      check (option string) "refused effort creates no thread to retain"
        None !retained_thread;
      let open Yojson.Safe.Util in
      check bool "no persistent thread, turn or history created" false
        (List.exists (fun request -> List.mem (request |> member "method" |> to_string)
          ["thread/start";"turn/start";"thread/inject_items"]) (captured_requests capture)))) pages;
  (* With no explicit effort, even a model whose advertised effort vocabulary
     is unknown to MASC remains runnable at its native default. *)
  with_fixture [init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed]
    (fun path -> check bool "default turn still runs after explicit refusal" true
      (Result.is_ok (run_fixture path)))
;;

(* An exhausted account runs no turn, so no [account/rateLimits/updated] ever
   arrives for it. [account/rateLimits/read] asks without a thread or a turn,
   and every metered limit of the per-limit map is kept; a bucket that does
   not name itself takes its key. *)
let test_rate_limits_read_without_turn () =
  let capture = Filename.temp_file "masc-rate-limits-capture-" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove capture) (fun () ->
    with_fixture ~close_before_turn:true ~capture_path:capture [init_result; account_chatgpt;
      {|{"id":3,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790300000},"secondary":null},"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790300000},"secondary":{"usedPercent":64,"windowDurationMins":10080,"resetsAt":1790800000}},"codex_other":{"primary":{"usedPercent":3,"windowDurationMins":300}}}}}|}]
      (fun path ->
        let outcome = Eio_main.run (fun env ->
          let config = { (Runtime_codex_config.default_config ()) with cli_path=path; admission_timeout_s=2. } in
          Runtime_codex_account_probe.read_rate_limits ~mgr:(Eio.Stdenv.process_mgr env)
            ~clock:(Eio.Stdenv.clock env) ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
            ~account:(fixture_account ()) config) in
        let report = match outcome with Ok report -> report | Error error -> fail (Runtime_codex_error.error_to_string error) in
        check string "source" "codex.account_rate_limits_read"
          (Runtime_provider_usage_window.source_to_string report.source);
        let seen =
          List.map
            (fun (w : Runtime_provider_usage_window.window) ->
              ( Option.value ~default:"-" w.limit_id
              , (match w.kind with
                 | Five_hour -> "5h" | Seven_day -> "7d"
                 | Duration_minutes m -> string_of_int (Runtime_provider_usage_window.Positive_minutes.to_int m) | Provider_label l -> l)
              , (match w.utilization with
                 | Percent p -> p
                 | Fraction _ | Usd _ | Credit_balance _ | Credit_unlimited | Credit_overage _
                 | Credit_retracted -> -1) ))
            report.windows
        in
        check (list (triple string string int)) "every bucket, keyed"
          [ ("codex", "5h", 100); ("codex", "7d", 64); ("codex_other", "5h", 3) ]
          seen;
        let channel = open_in capture in
        let requests = Fun.protect ~finally:(fun () -> close_in channel) (fun () ->
          let rec read acc = match input_line channel with
            | line -> read (Yojson.Safe.from_string line :: acc)
            | exception End_of_file -> List.rev acc in read []) in
        let open Yojson.Safe.Util in
        check (list string) "no thread or turn request"
          ["initialize";"initialized";"account/read";"account/rateLimits/read"]
          (List.map (fun json -> json |> member "method" |> to_string) requests)))
;;

(* [delete_threads] sends [initialize], then one [thread/delete] per id and
   no [account/read]. A refusal stays with its own id. *)
let test_thread_delete_answers_each_id () =
  let capture = Filename.temp_file "masc-thread-delete-capture-" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove capture) (fun () ->
    with_fixture ~close_before_turn:true ~capture_path:capture
      [ init_result
      ; {|{"id":2,"result":{}}|}
      ; {|{"id":3,"error":{"code":-32600,"message":"no rollout found for thread id thread-gone"}}|}
      ]
      (fun path ->
        let outcome = Eio_main.run (fun env ->
          let config = { (Runtime_codex_config.default_config ()) with cli_path=path; admission_timeout_s=2. } in
          Runtime_codex_account_probe.delete_threads ~mgr:(Eio.Stdenv.process_mgr env)
            ~clock:(Eio.Stdenv.clock env) ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
            ~account:(fixture_account ()) config
            [ "thread-kept"; "thread-gone" ]) in
        let answers = match outcome with
          | Ok answers -> answers
          | Error error -> fail (Runtime_codex_error.error_to_string error) in
        let seen =
          List.map
            (fun (thread_id, answer) ->
              ( thread_id
              , match answer with
                | Ok () -> "deleted"
                | Error (Runtime_codex_error.Rpc_error { method_; code; message; _ }) ->
                  Printf.sprintf "%s %s %s" method_
                    (Option.fold ~none:"-" ~some:string_of_int code) message
                | Error error -> Runtime_codex_error.error_to_string error ))
            answers
        in
        check (list (pair string string)) "one answer per id, in order"
          [ ("thread-kept", "deleted")
          ; ("thread-gone", "thread/delete -32600 no rollout found for thread id thread-gone")
          ]
          seen;
        let channel = open_in capture in
        let requests = Fun.protect ~finally:(fun () -> close_in channel) (fun () ->
          let rec read acc = match input_line channel with
            | line -> read (Yojson.Safe.from_string line :: acc)
            | exception End_of_file -> List.rev acc in read []) in
        let open Yojson.Safe.Util in
        check (list string) "initialize then one delete per id"
          ["initialize";"initialized";"thread/delete";"thread/delete"]
          (List.map (fun json -> json |> member "method" |> to_string) requests);
        check (list string) "each delete names its thread"
          ["thread-kept";"thread-gone"]
          (List.filter_map (fun json ->
             match json |> member "method" |> to_string with
             | "thread/delete" -> Some (json |> member "params" |> member "threadId" |> to_string)
             | _ -> None) requests)))
;;

(* [delete_threads] uses its own dedicated short timeout rather than inheriting
   a 300s turn [admission_timeout_s], and aborts a batch immediately on timeout
   instead of waiting out remaining thread ids on the wedged child. *)
let test_thread_delete_uses_dedicated_short_timeout () =
  check (float 0.0) "default thread delete timeout ceiling is 30s"
    30.0 Runtime_codex_account_probe.delete_threads_timeout_s;
  let capture = Filename.temp_file "masc-thread-delete-timeout-capture-" ".jsonl" in
  let stalled = Filename.temp_file "masc-thread-delete-stalled-" ".sh" in
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists capture then Sys.remove capture;
      if Sys.file_exists stalled then Sys.remove stalled)
    (fun () ->
       Out_channel.with_open_bin stalled (fun output ->
         output_string output "#!/bin/sh\n";
         output_string output "case \"$1\" in --masc-warmup) exit 0 ;; esac\n";
         output_string output "IFS= read -r req || exit 98\n";
         output_string output ("printf '%s\\n' \"$req\" >> " ^ shell_quote capture ^ "\n");
         output_string output ("printf '%s\\n' " ^ shell_quote init_result ^ "\n");
         output_string output "IFS= read -r req || exit 98\n";
         output_string output ("printf '%s\\n' \"$req\" >> " ^ shell_quote capture ^ "\n");
         output_string output "IFS= read -r req || exit 98\n";
         output_string output ("printf '%s\\n' \"$req\" >> " ^ shell_quote capture ^ "\n");
         output_string output "exec sleep 30\n");
       Unix.chmod stalled 0o700;
       warm_fresh_executable stalled;
       Eio_main.run (fun env ->
         let mgr = Eio.Stdenv.process_mgr env in
         let clock = Eio.Stdenv.clock env in
         let cwd = Eio.Path.(Eio.Stdenv.fs env / "/tmp") in
         let account = fixture_account () in
         let config =
           { (Runtime_codex_config.default_config ()) with
             cli_path = stalled
           ; admission_timeout_s = 300.0
           }
         in
         (match
            Runtime_codex_account_probe.delete_threads ~timeout_s:0.0 ~mgr ~clock ~cwd ~account
              config [ "thread-a" ]
          with
          | Error (Runtime_codex_error.Invalid_config _) -> ()
          | Error error -> fail (Runtime_codex_error.error_to_string error)
          | Ok _ -> fail "non-positive delete_threads timeout_s was accepted");
         let started_at = Unix.gettimeofday () in
         let outcome =
           Runtime_codex_account_probe.delete_threads ~timeout_s:0.5 ~mgr ~clock ~cwd ~account
             config [ "thread-stalled"; "thread-never-sent" ]
         in
         let elapsed = Unix.gettimeofday () -. started_at in
         (match outcome with
          | Error
              (Runtime_codex_error.Timeout
                { Runtime_timeout_payload.seconds; turn_accepted = Some false; _ }) ->
            check (float 0.001) "timeout reports dedicated delete_threads bound" 0.5 seconds
          | Error error -> fail (Runtime_codex_error.error_to_string error)
          | Ok _ -> fail "stalled thread/delete unexpectedly succeeded");
         check bool "stalled delete aborts promptly instead of inheriting 300s" true
           (elapsed < 10.0));
       let open Yojson.Safe.Util in
       let requests = captured_requests capture in
       check (list string) "timed-out batch stops before sending later thread ids"
         [ "initialize"; "initialized"; "thread/delete" ]
         (List.map (fun json -> json |> member "method" |> to_string) requests);
       check (list string) "only the first thread id was sent before abort"
         [ "thread-stalled" ]
         (List.filter_map
            (fun json ->
               match json |> member "method" |> to_string with
               | "thread/delete" ->
                 Some (json |> member "params" |> member "threadId" |> to_string)
               | _ -> None)
            requests))
;;

(* Concurrent turn endings for the same Codex account serialize into one worker
   and coalesce pending thread ids into batched passes, while independent
   accounts drain without blocking each other. *)
let test_forgotten_thread_delete_serializes_and_coalesces_per_account () =
  let queue = Keeper_codex_runtime.For_testing.create_forgotten_thread_delete_queue () in
  let saved = Eio_context.snapshot_state () in
  Fun.protect ~finally:(fun () -> Eio_context.restore_state saved) (fun () ->
    Eio_main.run (fun _env ->
      let burst_batches = ref [] in
      Eio.Switch.run (fun root_sw ->
        Eio_context.set_switch root_sw;
        let run_batch items = burst_batches := !burst_batches @ [ items ] in
        Keeper_codex_runtime.For_testing.enqueue_forgotten_thread_delete queue
          ~account_key:"acct-burst" ~keeper_name:"keeper-a" ~run_batch [ "t1" ];
        Keeper_codex_runtime.For_testing.enqueue_forgotten_thread_delete queue
          ~account_key:"acct-burst" ~keeper_name:"keeper-b" ~run_batch [ "t2"; "t1" ];
        Keeper_codex_runtime.For_testing.enqueue_forgotten_thread_delete queue
          ~account_key:"acct-burst" ~keeper_name:"keeper-c" ~run_batch [ "t3" ]);
      check (list (list (pair string string)))
        "concurrent turn endings coalesce and deduplicate into one batch"
        [ [ "t1", "keeper-a"; "t2", "keeper-b"; "t3", "keeper-c" ] ]
        !burst_batches;
      let acct_a_batches = ref [] in
      let acct_b_batches = ref [] in
      let in_flight = ref 0 in
      let max_in_flight = ref 0 in
      let batch1_started, signal_batch1_started = Eio.Promise.create () in
      let release_batch1, signal_release_batch1 = Eio.Promise.create () in
      let acct_b_done, signal_acct_b_done = Eio.Promise.create () in
      Eio.Switch.run (fun root_sw ->
        Eio_context.set_switch root_sw;
        let run_a items =
          incr in_flight;
          if !in_flight > !max_in_flight then max_in_flight := !in_flight;
          Fun.protect
            ~finally:(fun () -> decr in_flight)
            (fun () ->
               if !acct_a_batches = [] then (
                 Eio.Promise.resolve signal_batch1_started ();
                 Eio.Promise.await release_batch1);
               acct_a_batches := !acct_a_batches @ [ items ])
        in
        let run_b items =
          acct_b_batches := !acct_b_batches @ [ items ];
          Eio.Promise.resolve signal_acct_b_done ()
        in
        Keeper_codex_runtime.For_testing.enqueue_forgotten_thread_delete queue
          ~account_key:"acct-a" ~keeper_name:"keeper-1" ~run_batch:run_a [ "a1" ];
        Eio.Promise.await batch1_started;
        Keeper_codex_runtime.For_testing.enqueue_forgotten_thread_delete queue
          ~account_key:"acct-a" ~keeper_name:"keeper-2" ~run_batch:run_a [ "a2" ];
        Keeper_codex_runtime.For_testing.enqueue_forgotten_thread_delete queue
          ~account_key:"acct-a" ~keeper_name:"keeper-3" ~run_batch:run_a [ "a3"; "a2" ];
        Keeper_codex_runtime.For_testing.enqueue_forgotten_thread_delete queue
          ~account_key:"acct-a" ~keeper_name:"keeper-4" ~run_batch:run_a [ "a4" ];
        Keeper_codex_runtime.For_testing.enqueue_forgotten_thread_delete queue
          ~account_key:"acct-b" ~keeper_name:"keeper-b" ~run_batch:run_b [ "b1" ];
        Eio.Promise.await acct_b_done;
        check int "acct-a stays serialized at max 1 concurrent batch" 1 !max_in_flight;
        Eio.Promise.resolve signal_release_batch1 ());
      check int "max in-flight batches for acct-a never exceeds 1" 1 !max_in_flight;
      check (list (list (pair string string)))
        "in-flight arrivals coalesce into one follow-up batch"
        [ [ "a1", "keeper-1" ]
        ; [ "a2", "keeper-2"; "a3", "keeper-3"; "a4", "keeper-4" ]
        ]
        !acct_a_batches;
      check (list (list (pair string string)))
        "other accounts drain independently without blocking on acct-a"
        [ [ "b1", "keeper-b" ] ]
        !acct_b_batches;
      let restart_batches = ref [] in
      Eio.Switch.run (fun root_sw ->
        Eio_context.set_switch root_sw;
        Keeper_codex_runtime.For_testing.enqueue_forgotten_thread_delete queue
          ~account_key:"acct-a" ~keeper_name:"keeper-5"
          ~run_batch:(fun items -> restart_batches := !restart_batches @ [ items ])
          [ "a5" ]);
      check (list (list (pair string string)))
        "a drained account queue restarts cleanly on later turns"
        [ [ "a5", "keeper-5" ] ]
        !restart_batches))
;;

(* End-to-end wire check: two turn endings on the same Codex account spawn one
   app-server and send both thread/delete RPCs in a single pass. *)
let test_forgotten_thread_delete_after_turn_coalesces_over_wire () =
  let capture = Filename.temp_file "masc-thread-delete-coalesce-" ".jsonl" in
  let account_home = Filename.temp_dir "masc-codex-coalesce-home-" "" in
  let saved = Eio_context.snapshot_state () in
  Fun.protect
    ~finally:(fun () ->
      Eio_context.restore_state saved;
      if Sys.file_exists capture then Sys.remove capture;
      if Sys.file_exists account_home then Unix.rmdir account_home)
    (fun () ->
       with_fixture ~close_before_turn:true ~capture_path:capture
         [ init_result
         ; {|{"id":2,"result":{}}|}
         ; {|{"id":3,"result":{}}|}
         ]
         (fun path ->
            Eio_main.run (fun env ->
              let clock = Eio.Stdenv.clock env in
              let cwd = Eio.Path.(Eio.Stdenv.fs env / "/tmp") in
              let account = fixture_account ~account_home () in
              let config =
                { (Runtime_codex_config.default_config ()) with
                  cli_path = path
                ; admission_timeout_s = 300.0
                }
              in
              Eio.Switch.run (fun root_sw ->
                Eio_context.set_switch root_sw;
                Keeper_codex_runtime.For_testing.delete_forgotten_threads_after_turn
                  ~timeout_s:2.0 ~keeper_name:"keeper-a" ~clock ~cwd ~account config
                  [ "thread-one" ];
                Keeper_codex_runtime.For_testing.delete_forgotten_threads_after_turn
                  ~timeout_s:2.0 ~keeper_name:"keeper-b" ~clock ~cwd ~account config
                  [ "thread-two"; "thread-one" ])));
       let open Yojson.Safe.Util in
       let requests = captured_requests capture in
       check (list string) "two turn endings spawn one app-server for both deletes"
         [ "initialize"; "initialized"; "thread/delete"; "thread/delete" ]
         (List.map (fun json -> json |> member "method" |> to_string) requests);
       check (list string) "both forgotten thread ids are batched without duplicates"
         [ "thread-one"; "thread-two" ]
         (List.filter_map
            (fun json ->
               match json |> member "method" |> to_string with
               | "thread/delete" ->
                 Some (json |> member "params" |> member "threadId" |> to_string)
               | _ -> None)
            requests))
;;

(* A Keeper turn refused for spent usage names no reset, so the turn driver
   records an observation with no end, and a lane with no other candidate
   asked the spent account again at every rest cap: on 2026-09-29 three
   Keepers on one Codex account were refused about every 15 minutes with
   "try again at Oct 4th". The read that refusal starts had the reset and
   wrote it only to the operator table. *)
let codex_spent_window ?resets_at () =
  let reset =
    match resets_at with
    | Some resets_at -> Printf.sprintf {|,"resetsAt":%d|} resets_at
    | None -> ""
  in
  Printf.sprintf
    {|{"id":3,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":10080%s},"secondary":null},"rateLimitsByLimitId":null}}|}
    reset
;;

(* The reset a read states is ahead of the moment it arrives, so the
   fixture's reset is taken from the wall clock when the fixture is built. *)
let seconds_per_week = 7 * 24 * 60 * 60

let reset_a_week_ahead () = int_of_float (Unix.gettimeofday ()) + seconds_per_week

(* 2026-09-25, before any run of this suite: a stale backend's answer. *)
let reset_already_past = 1790300000

(* The refused turn's record, then the read it starts, to its end: the root
   switch returns only after the forked read has finished. *)
let read_after_spent_usage_refusal ~provider_id read_result =
  let scope = Runtime_quota_window.scope_of_credential ~provider_id None in
  with_fixture [init_result; account_chatgpt; read_result] (fun path ->
    let saved = Eio_context.snapshot_state () in
    Fun.protect ~finally:(fun () -> Eio_context.restore_state saved) (fun () ->
      Eio_main.run (fun env ->
        let clock = Eio.Stdenv.clock env in
        let cwd = Eio.Path.(Eio.Stdenv.fs env / "/tmp") in
        let codex =
          ({ cli_path = path; account_home = Masc_test_deps.codex_account (); model = None; speed = None; timeout_s = 2.0 } : Runtime_execution.codex_app_server)
        in
        Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope;
        Eio.Switch.run (fun root_sw ->
          Eio_context.set_switch root_sw;
          check bool "the refusal starts a read" true
            (Runtime_provider_usage_read.read_codex_after_spent_usage_refusal ~clock ~cwd ~scope
                        ~account:(Masc_test_deps.authorized_account codex.account_home) codex
             = Runtime_provider_usage_read.Started)))));
  (match Runtime_provider_usage_window.state ~scope with
   | Runtime_provider_usage_window.Reported _ -> ()
   | Runtime_provider_usage_window.Not_reported_since_start
   | Runtime_provider_usage_window.Reported_no_windows _ ->
     fail "the read after the refusal recorded no window");
  scope
;;

(* The observation the refusal left: no stated reset, still holding the
   account back until its fallback cap. *)
let check_refusal_observation_kept ~scope =
  let now = Unix.gettimeofday () in
  check (option (float 0.0)) "no reset is planted" None
    (Runtime_quota_window.active_until ~scope ~now);
  check bool "the refusal's observation still holds the account back" true
    (Runtime_quota_window.is_exhausted ~scope ~now)
;;

(* The read's stated reset replaces the observation, so the walk does not
   call the account again before it. *)
let check_rests_until ~scope expected =
  check (option (float 0.0)) "the read's reset rests the account" (Some (Float.of_int expected))
    (Runtime_quota_window.active_until ~scope ~now:(Unix.gettimeofday ()))
;;

let test_spent_usage_read_rests_until_the_spent_limit_resets () =
  let reset = reset_a_week_ahead () in
  check_rests_until
    ~scope:(read_after_spent_usage_refusal ~provider_id:"spent-usage-one-limit"
      (codex_spent_window ~resets_at:reset ()))
    reset
;;

(* The refusal names neither limit, so a limit spent for the week must not
   hold a call whose limit has room in an hour. *)
let test_spent_usage_read_rests_until_the_earliest_spent_limit () =
  let later = reset_a_week_ahead () in
  let earlier = later - seconds_per_week + 3600 in
  let report = Printf.sprintf
    {|{"id":3,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"resetsAt":%d}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":100,"resetsAt":%d}},"unrelated":{"primary":{"usedPercent":100,"resetsAt":%d}}}}}|}
    earlier earlier later in
  check_rests_until
    ~scope:(read_after_spent_usage_refusal ~provider_id:"spent-usage-multiple-buckets" report)
    earlier
;;

(* A limit still read as spent after the reset it stated is a stale answer
   whose bound is unknown, and it may be the limit that refused the call:
   its past reset is the earliest, names no rest, and the refusal's
   observation stays, even beside a limit spent for the week. *)
let test_spent_usage_read_with_a_stale_limit_keeps_the_observation () =
  let report = Printf.sprintf
    {|{"id":3,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"resetsAt":%d}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":100,"resetsAt":%d}},"unrelated":{"primary":{"usedPercent":100,"resetsAt":%d}}}}}|}
    reset_already_past reset_already_past (reset_a_week_ahead ()) in
  check_refusal_observation_kept
    ~scope:(read_after_spent_usage_refusal ~provider_id:"spent-usage-stale-limit" report)
;;

let test_spent_usage_read_without_a_reset_keeps_the_observation () =
  check_refusal_observation_kept
    ~scope:
      (read_after_spent_usage_refusal ~provider_id:"spent-usage-read-no-reset"
         (codex_spent_window ()))
;;

(* A reset already past would replace the observation with a window that has
   ended, and the next cycle would call the spent account with no rest. *)
let test_spent_usage_read_with_a_past_reset_keeps_the_observation () =
  check_refusal_observation_kept
    ~scope:
      (read_after_spent_usage_refusal ~provider_id:"spent-usage-read-past-reset"
         (codex_spent_window ~resets_at:reset_already_past ()))
;;

(* The start read of the same answer is the operator projection only. *)
let test_start_read_of_a_spent_account_rests_nothing () =
  let scope =
    Runtime_quota_window.scope_of_credential ~provider_id:"spent-usage-start-read" None
  in
  with_fixture [init_result; account_chatgpt; codex_spent_window ~resets_at:(reset_a_week_ahead ()) ()] (fun path ->
    Eio_main.run (fun env ->
      let codex =
        ({ cli_path = path; account_home = Masc_test_deps.codex_account (); model = None; speed = None; timeout_s = 2.0 } : Runtime_execution.codex_app_server)
      in
      match
        Runtime_provider_usage_read.read_codex ~mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env) ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp") ~scope codex
      with
      | Ok () -> ()
      | Error detail -> fail detail));
  check bool "the start read rests nothing" false
    (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ()))
;;

let test_supported_account_modes () =
  List.iter (fun (account, requires_auth, expected) ->
    let account_result = Yojson.Safe.to_string (`Assoc
      [ "id", `Int 2; "result", `Assoc
        [ "account", account; "requiresOpenaiAuth", `Bool requires_auth ] ]) in
    with_fixture
      [ init_result; account_result; thread_result; turn_result; item_completed; turn_completed ]
      (fun path -> match run_fixture path with
        | Error error -> fail (Runtime_codex_error.error_to_string error)
        | Ok turn ->
          check bool "authentication" true (turn.subscription = expected);
          check string "actual turn completed" "MASC_SUBSCRIPTION_OK" turn.text))
    [ `Assoc [ "type", `String "apiKey" ], true, Runtime_codex_config.Api_key
    ; `Null, false, Provider_managed
    ; `Assoc [ "type", `String "amazonBedrock" ], true, Amazon_bedrock ]
;;

(* Runs one fixture turn and returns its result with the argv the client was
   started with. The fixture writes "$@" before it reads its first frame, so a
   turn refused after the spawn still leaves the argv behind. *)
let run_capturing_client_argv ?account_home ?isolated_home ?context_window ?full_shell_boundary ~native () =
  let thread, thread_result =
    match native with
    | Runtime_native_tools.Native_none -> Runtime_codex_config.Ephemeral, isolated_thread_result
    | Runtime_native_tools.Native_read | Runtime_native_tools.Native_full ->
      Runtime_codex_config.(Persistent Start), thread_result
  in
  let argv_path = Filename.temp_file "codex-native-argv-" ".txt" in
  Fun.protect ~finally:(fun () -> Sys.remove argv_path) (fun () ->
    let result =
      with_fixture [init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed]
        (fun path ->
          let original = In_channel.with_open_bin path In_channel.input_all in
          let lines = String.split_on_char '\n' original in
          let instrumented = match lines with
            | shebang :: warmup :: rest ->
              String.concat "\n" (shebang :: warmup ::
                ("printf '%s\\n' \"$@\" > " ^ shell_quote argv_path) :: rest)
            | _ -> fail "invalid fixture script" in
          Out_channel.with_open_bin path (fun output -> output_string output instrumented);
          run_fixture ~thread ?account_home ?isolated_home ~native ?context_window ?full_shell_boundary path) in
    result, In_channel.with_open_bin argv_path In_channel.input_lines)
;;

let check_admitted = function
  | Ok _ -> ()
  | Error error -> fail (Runtime_codex_error.error_to_string error)
;;

let apps_override = "features.apps=false"

(* MASC's own permissions profiles, as the client's command line defines them
   (RFC-a-keeper-built-in-tool-reads-only-its-own-folder §3.2). *)
let read_profile_overrides =
  [ "-c"; {|permissions.masc-keeper-read.filesystem={":minimal"="read",":workspace_roots"="read"}|}
  ; "-c"; {|default_permissions="masc-keeper-read"|}
  ]
;;

let fixture_full_profile_overrides =
  [ "-c"; {|permissions.masc-keeper-full.extends=":workspace"|}
  ; "-c"
  ; {|permissions.masc-keeper-full.filesystem={"/fixture/refused"="deny",":workspace_roots"="write","/fixture/home"="write"}|}
  ; "-c"; {|shell_environment_policy.set.HOME="/fixture/home"|}
  ; "-c"; "shell_environment_policy.ignore_default_excludes=false"
  ]
;;

(* How many times the argv turns the account's apps off: one "-c" followed by
   the override. *)
let apps_override_count argv =
  let rec count total = function
    | "-c" :: value :: rest when String.equal value apps_override -> count (total + 1) rest
    | _ :: rest -> count total rest
    | [] -> total in
  count 0 argv
;;

(* An account home of a test's own, with [config] as its config.toml when
   given. The argv a client on the account home starts with depends on that
   file, so a case that pins the argv never reads the home of the process. *)
let with_account_home ?config f =
  let account_home = Filename.temp_dir "masc-codex-account-home-" "" in
  let config_path = Filename.concat account_home "config.toml" in
  Option.iter
    (fun body -> Out_channel.with_open_bin config_path (fun output -> output_string output body))
    config;
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists config_path then Sys.remove config_path;
      Unix.rmdir account_home)
    (fun () -> f account_home)
;;

let test_client_argv_carries_posture_and_sub_agent_overrides () =
  with_account_home @@ fun account_home ->
  List.iter (fun (native, context_window) ->
    let result, argv = run_capturing_client_argv ~account_home ~native ?context_window () in
    check_admitted result;
    let expected = ["app-server"; "--stdio"] @
      (match context_window with
       | None -> []
       | Some tokens -> ["-c"; Printf.sprintf "model_context_window=%d" tokens]) @
      (match native with
       | Runtime_native_tools.Native_read ->
         ["-c"; "features.shell_tool=false"; "-c"; "features.unified_exec=false"]
       | Runtime_native_tools.Native_full | Runtime_native_tools.Native_none -> []) @
      read_profile_overrides @
      (match native with
       | Runtime_native_tools.Native_full -> fixture_full_profile_overrides
       | Runtime_native_tools.Native_read | Runtime_native_tools.Native_none -> []) @
      ["-c"; "project_root_markers=[]"] @
      (* The model catalog picks the version when only features.multi_agent
         is off, so the switch that counts is [agents] enabled. *)
      ["-c"; "agents.enabled=false"; "-c"; "features.multi_agent_v2=false"] @
      (* The ChatGPT account's connected apps stay closed whatever the
         posture (#55228). *)
      ["-c"; apps_override] in
    check (list string) "same process receives the posture-scoped, sub-agent and account apps overrides" expected argv;
    check int "account apps are turned off exactly once" 1 (apps_override_count argv))
    [Runtime_native_tools.Native_read, None;
     Runtime_native_tools.Native_full, Some 872000;
     Runtime_native_tools.Native_none, None]
;;

(* [thread/start] under a none posture asks for the turn's tools and nothing
   else. Codex refuses such a start with an execution environment, without
   both instruction fields, or with a tool that has a namespace. *)
let test_native_none_starts_an_isolated_thread () =
  let tool : Runtime_codex_turn.dynamic_tool =
    { name = "masc_probe"
    ; description = "Return a deterministic fixture marker"
    ; input_schema = `Assoc [ "type", `String "object" ]
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { success = true; content = "unused"; content_blocks = None; abort_turn = None
          ; on_response_sent = None })
    }
  in
  let capture_path = Filename.temp_file "masc-codex-isolated-" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove capture_path) (fun () ->
    with_fixture ~capture_path
      [ init_result; account_chatgpt; isolated_thread_result; turn_result; item_completed
      ; turn_completed ]
      (fun path ->
         check_admitted
           (run_fixture ~native:Runtime_native_tools.Native_none
              ~thread:Runtime_codex_config.Ephemeral ~dynamic_tools:[ tool ]
              ~developer_instructions:"the run's policy" path));
    let open Yojson.Safe.Util in
    let sent =
      captured_requests capture_path
      |> List.find (fun request -> member "method" request = `String "thread/start")
      |> member "params"
    in
    let field name expected =
      check string name expected (Yojson.Safe.to_string (member name sent))
    in
    field "isolatedDynamicTools" "true";
    field "ephemeral" "true";
    field "environments" "[]";
    field "baseInstructions" {|"the run's policy"|};
    field "developerInstructions" {|""|};
    check (list (list string)) "a tool is its name, its description and its schema"
      [ [ "description"; "inputSchema"; "name" ] ]
      (member "dynamicTools" sent |> to_list
       |> List.map (fun tool -> List.sort String.compare (keys tool))))
;;

(* A Codex that does not know the field ignores it and answers without it. Its
   own tools are on, so no turn is sent. *)
let test_a_thread_that_is_not_isolated_gets_no_turn () =
  let refused what thread_answer =
    let capture_path = Filename.temp_file "masc-codex-not-isolated-" ".jsonl" in
    Fun.protect ~finally:(fun () -> Sys.remove capture_path) (fun () ->
      with_fixture ~capture_path
        [ init_result; account_chatgpt; thread_answer; turn_result; item_completed; turn_completed ]
        (fun path ->
           match
             run_fixture ~native:Runtime_native_tools.Native_none
               ~thread:Runtime_codex_config.Ephemeral path
           with
           | Error Runtime_codex_error.Thread_not_isolated -> ()
           | Error error -> fail (Runtime_codex_error.error_to_string error)
           | Ok _ -> failf "%s: a turn ran beside Codex's own tools" what);
      check bool (what ^ ": no turn was sent") false
        (List.exists
           (fun request -> Yojson.Safe.Util.member "method" request = `String "turn/start")
           (captured_requests capture_path)))
  in
  let answers value =
    Printf.sprintf
      {|{"id":3,"result":{"thread":{"id":"thread-1"},"model":"gpt-fixture","isolatedDynamicTools":%s}}|}
      value
  in
  refused "no answer" thread_result;
  List.iter (fun value -> refused value (answers value)) [ "false"; "null" ]
;;

(* Codex isolates a new ephemeral thread only. *)
let test_native_none_is_refused_on_a_kept_thread () =
  with_fixture
    [ init_result; account_chatgpt; isolated_thread_result; turn_result; item_completed
    ; turn_completed ]
    (fun path ->
       List.iter
         (fun mode ->
            match
              run_fixture ~native:Runtime_native_tools.Native_none
                ~thread:(Runtime_codex_config.Persistent mode) path
            with
            | Error (Runtime_codex_error.Invalid_config _) -> ()
            | Error error -> fail (Runtime_codex_error.error_to_string error)
            | Ok _ -> fail "a kept thread ran under none")
         [ Runtime_codex_config.Start; Resume { thread_id = "thread-1" } ])
;;

(* The folder of the client's install that the full profile reads again
   when a refused folder holds it (RFC-a-keeper-built-in-tool-reads-only-its-own-folder
   §1.2): the version folder of a standalone install, the [@openai] folder of
   an npm install, and the folder of any other executable. *)
let test_executable_folder_names_the_install () =
  let root = Unix.realpath (Filename.temp_dir "masc-codex-install-" "") in
  let made relative =
    let path = Filename.concat root relative in
    Fs_compat.mkdir_p (Filename.dirname path);
    Out_channel.with_open_bin path (fun (_ : out_channel) -> ());
    path
  in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let standalone = made "standalone/releases/v1/bin/codex" in
    ignore (made "standalone/releases/v1/codex-package.json" : string);
    check string "a standalone install reads its version folder"
      (Filename.concat root "standalone/releases/v1")
      (Runtime_codex_process.executable_folder standalone);
    let npm = made "npm/node_modules/@openai/codex/bin/codex.js" in
    check string "an npm install reads the folder that holds the platform package"
      (Filename.concat root "npm/node_modules/@openai")
      (Runtime_codex_process.executable_folder npm);
    let other = made "other/bin/codex" in
    check string "any other executable reads its own folder"
      (Filename.concat root "other/bin")
      (Runtime_codex_process.executable_folder other))
;;

let write_capturing_fixture ~argv_path path =
  with_fixture
    [init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed]
    (fun generated ->
      let original = In_channel.with_open_bin generated In_channel.input_all in
      let lines = String.split_on_char '\n' original in
      let instrumented = match lines with
        | shebang :: warmup :: rest ->
          String.concat "\n" (shebang :: warmup ::
            ("printf '%s\\n' \"$@\" > " ^ shell_quote argv_path) :: rest)
        | _ -> fail "invalid fixture script" in
      Fs_compat.mkdir_p (Filename.dirname path);
      Out_channel.with_open_bin path (fun output -> output_string output instrumented);
      Unix.chmod path 0o700;
      warm_fresh_executable path)
;;

(* Under [extends = ":workspace"], Linux bubblewrap ignores "read" entries
   under "deny" parents, so the full profile carves a strictly contained
   executable folder out along the directory spine (on both Linux and macOS)
   and refuses an executable lying directly inside a refused folder before
   spawning. *)
let test_full_profile_reads_a_refused_executable_folder_again () =
  let root = Unix.realpath (Filename.temp_dir "masc-codex-boundary-" "") in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
  let argv_path = Filename.concat root "argv.txt" in
  let touch path =
    Fs_compat.mkdir_p (Filename.dirname path);
    Out_channel.with_open_bin path (fun (_ : out_channel) -> ())
  in
  let refused_parent = Filename.concat root "refused_parent" in
  let secret_txt = Filename.concat refused_parent "secret.txt" in
  let secret_dir = Filename.concat refused_parent "secret_dir" in
  let linked_target = Filename.concat secret_dir "linked.txt" in
  let home_container = Filename.concat refused_parent "home_container" in
  let inner_home = Filename.concat home_container "home" in
  let outer_home = Filename.concat root "home" in
  let pkg = Filename.concat refused_parent "pkg" in
  let pkg_bin = Filename.concat pkg "bin/fixture_codex" in
  let outside_file = Filename.concat root "outside/secret.txt" in
  let direct_folder = Filename.concat root "direct_folder" in
  let direct_bin = Filename.concat direct_folder "fixture_codex" in
  let refused_account_home = Filename.concat root "account_home" in
  let acct_secret = Filename.concat refused_account_home "secret.txt" in
  let acct_pkg = Filename.concat refused_account_home "pkg" in
  let acct_bin = Filename.concat acct_pkg "bin/fixture_codex" in
  List.iter touch
    [ secret_txt
    ; linked_target
    ; Filename.concat pkg "codex-package.json"
    ; outside_file
    ; acct_secret
    ; Filename.concat acct_pkg "codex-package.json"
    ];
  Fs_compat.mkdir_p inner_home;
  write_capturing_fixture ~argv_path pkg_bin;
  write_capturing_fixture ~argv_path direct_bin;
  write_capturing_fixture ~argv_path acct_bin;
  Unix.symlink (Filename.concat root "does-not-exist")
    (Filename.concat refused_parent "dangling_link");
  Unix.symlink outside_file (Filename.concat refused_parent "outside_link");
  Unix.symlink linked_target (Filename.concat refused_parent "inside_link");
  Unix.symlink pkg_bin (Filename.concat refused_parent "exec_link");
  let quoted path = "\"" ^ path ^ "\"" in
  let deny path = quoted path ^ {|="deny"|} in
  let write path = quoted path ^ {|="write"|} in
  let full_filesystem = "permissions.masc-keeper-full.filesystem=" in
  let profile_entries argv =
    match List.find_opt (String.starts_with ~prefix:full_filesystem) argv with
    | None -> fail "missing full profile filesystem override"
    | Some line ->
      let prefix_len = String.length full_filesystem + 1 in
      let inner = String.sub line prefix_len (String.length line - prefix_len - 1) in
      String.split_on_char ',' inner
  in
  let run_at ~account_home ~cli_path refused home =
    if Sys.file_exists argv_path then Sys.remove argv_path;
    let result =
      run_fixture ~account_home ~native:Runtime_native_tools.Native_full
        ~full_shell_boundary:(Some { Runtime_codex_config.refused; home })
        cli_path
    in
    let argv =
      if Sys.file_exists argv_path
      then Some (In_channel.with_open_bin argv_path In_channel.input_lines)
      else None
    in
    result, argv
  in
  let run_ok ~account_home ~cli_path refused home =
    match run_at ~account_home ~cli_path refused home with
    | result, Some argv ->
      check_admitted result;
      profile_entries argv
    | result, None ->
      check_admitted result;
      fail "expected client argv to be captured"
  in
  let run_refused ~label ~account_home ~cli_path refused =
    match run_at ~account_home ~cli_path refused outer_home with
    | Error (Runtime_codex_error.Invalid_config _), argv ->
      check bool (label ^ " stops before spawning") true (Option.is_none argv)
    | Ok _, _ -> fail (label ^ " must fail with Invalid_config")
    | Error error, _ -> fail (Runtime_codex_error.error_to_string error)
  in
  with_account_home @@ fun account_home ->
  let carved_expected =
    List.sort_uniq String.compare [ home_container; secret_txt; secret_dir; linked_target ]
  in
  let reopened home = [ {|":workspace_roots"="write"|}; write home ] in
  check (list string) "a refused parent carves out the executable folder along its spine"
    (List.map deny carved_expected @ reopened outer_home)
    (run_ok ~account_home ~cli_path:pkg_bin [ refused_parent ] outer_home);
  check (list string) "a sibling that holds the HOME stays denied around it"
    (List.map deny carved_expected @ reopened inner_home)
    (run_ok ~account_home ~cli_path:pkg_bin [ refused_parent ] inner_home);
  check (list string) "a HOME nearer the client keeps it writable"
    (deny refused_parent :: reopened pkg)
    (run_ok ~account_home ~cli_path:pkg_bin [ refused_parent ] pkg);
  check (list string) "a refused folder that does not hold the client adds nothing"
    ({|"/fixture/refused"="deny"|} :: reopened outer_home)
    (run_ok ~account_home ~cli_path:pkg_bin [ "/fixture/refused" ] outer_home);
  run_refused ~label:"an executable directly inside a refused folder"
    ~account_home ~cli_path:direct_bin [ direct_folder ];
  run_refused ~label:"a nested refused folder equal to the executable folder"
    ~account_home ~cli_path:pkg_bin [ refused_parent; pkg ];
  let expected_account_denied =
    List.sort_uniq String.compare
      (acct_secret
       :: List.map (Filename.concat refused_account_home)
            [ "auth.json"
            ; "config.toml"
            ; "sessions"
            ; "archived_sessions"
            ; "history.jsonl"
            ; "log"
            ; "memories"
            ; "sqlite"
            ; "shell_snapshots"
            ])
  in
  check (list string) "a carved Codex home also denies runtime state entries"
    (List.map deny expected_account_denied @ reopened outer_home)
    (run_ok ~account_home:refused_account_home ~cli_path:acct_bin [ refused_account_home ] outer_home)
;;

(* A client on the account home turns off each MCP server the account's
   config.toml declares: those servers run outside the OS sandbox
   (RFC-a-keeper-built-in-tool-reads-only-its-own-folder §3.2). A name with a
   dot stays one key inside the inline table. *)
let test_account_mcp_servers_are_turned_off () =
  let config =
    String.concat "\n"
      [ "[mcp_servers.alpha]"; {|command = "alpha"|}; ""
      ; {|[mcp_servers."dotted.name"]|}; {|command = "dotted"|}; "" ]
  in
  with_account_home ~config (fun account_home ->
    let result, argv =
      run_capturing_client_argv ~account_home ~native:Runtime_native_tools.Native_read ()
    in
    check_admitted result;
    check bool "each declared server is turned off by name" true
      (List.mem {|mcp_servers={"alpha"={enabled=false},"dotted.name"={enabled=false}}|} argv));
  with_account_home (fun account_home ->
    let _, argv =
      run_capturing_client_argv ~account_home ~native:Runtime_native_tools.Native_read ()
    in
    check bool "an account home with no config.toml adds no MCP override" false
      (List.exists (String.starts_with ~prefix:"mcp_servers") argv))
;;

(* The readiness home writes its own feature list and repeats each key as a
   "-c". Built by the same [prepare] the verification lane uses, it must not
   add a second apps override, and its own overrides must still arrive. *)
let test_readiness_home_turns_account_apps_off_once () =
  let temp_dir prefix =
    let path = Filename.temp_file prefix "" in
    Sys.remove path;
    Unix.mkdir path 0o700;
    path in
  let account_home = temp_dir "masc-codex-apps-account-" in
  let directory = temp_dir "masc-codex-apps-readiness-" in
  let isolated_home = match
      Runtime_verification_codex_home.prepare ~source_home:account_home ~directory ()
    with
    | Ok home -> home
    | Error detail -> fail detail in
  Fun.protect ~finally:(fun () ->
    Sys.remove (Filename.concat isolated_home "config.toml");
    Unix.rmdir isolated_home; Unix.rmdir directory; Unix.rmdir account_home) (fun () ->
    List.iter (fun native ->
      let result, argv = run_capturing_client_argv ~account_home ~isolated_home ~native () in
      check_admitted result;
      check bool "the readiness home's own overrides arrive" true
        (List.mem "features.plugins=false" argv);
      check int "account apps are turned off exactly once with a readiness home" 1
        (apps_override_count argv))
      [ Runtime_native_tools.Native_read; Runtime_native_tools.Native_full;
        Runtime_native_tools.Native_none ])
;;

let test_declared_cwd_reaches_spawn () =
  let workspace = temp_workspace "masc-codex-cwd-" in
  let marker = Filename.concat workspace "spawn-cwd.txt" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree workspace)
    (fun () ->
       with_fixture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; turn_completed
         ]
         (fun fixture ->
            let wrapper = Filename.temp_file "masc-codex-cwd-wrapper-" ".sh" in
            Fun.protect
              ~finally:(fun () -> Sys.remove wrapper)
              (fun () ->
                 let output = open_out_bin wrapper in
                 output_string output "#!/bin/sh\n";
                 output_string output ("pwd > " ^ shell_quote marker ^ "\n");
                 output_string output
                   ("exec " ^ shell_quote fixture ^ " \"$@\"\n");
                 close_out output;
                 Unix.chmod wrapper 0o700;
                 (match run_fixture ~cwd:workspace wrapper with
                  | Error error ->
                    fail (Runtime_codex_error.error_to_string error)
                  | Ok _ -> ());
                 let input = open_in_bin marker in
                 let observed =
                   Fun.protect
                     ~finally:(fun () -> close_in input)
                     (fun () -> input_line input)
                 in
                 check string
                   "spawn cwd"
                   (Unix.realpath workspace)
                   (Unix.realpath observed))))
;;

let test_protocol_uses_spawn_cwd_and_named_permissions () =
  let workspace = temp_workspace "masc-codex-protocol-cwd-" in
  let capture_path = Filename.temp_file "masc-codex-protocol-" ".jsonl" in
  Fun.protect
    ~finally:(fun () ->
      cleanup_tree workspace;
      Sys.remove capture_path)
    (fun () ->
       with_fixture
         ~capture_path
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; turn_completed
         ]
         (fun fixture ->
            match run_fixture ~cwd:workspace fixture with
            | Error error -> fail (Runtime_codex_error.error_to_string error)
            | Ok _ -> ());
       let requests =
         In_channel.with_open_bin capture_path (fun input ->
           In_channel.input_lines input |> List.map Yojson.Safe.from_string)
       in
       let initialize =
         List.find
           (fun json -> Yojson.Safe.Util.member "id" json = `Int 1)
           requests
       in
       let thread_start =
         List.find
           (fun json -> Yojson.Safe.Util.member "id" json = `Int 3)
           requests
       in
       let client_info =
         initialize
         |> Yojson.Safe.Util.member "params"
         |> Yojson.Safe.Util.member "clientInfo"
       in
       let params = Yojson.Safe.Util.member "params" thread_start in
       check string
         "client version SSOT"
         Build_version.current
         (client_info |> Yojson.Safe.Util.member "version" |> Yojson.Safe.Util.to_string);
       check string
         "protocol cwd"
         (Unix.realpath workspace)
         (params
          |> Yojson.Safe.Util.member "cwd"
          |> Yojson.Safe.Util.to_string
          |> Unix.realpath);
       check string
         "named permissions"
         "masc-keeper-read"
         (params |> Yojson.Safe.Util.member "permissions" |> Yojson.Safe.Util.to_string);
       check bool
         "legacy sandbox omitted"
         true
         (Yojson.Safe.Util.member "sandbox" params = `Null))
;;

(* [permissions] takes a named profile id, which is a different value space
   from the CLI's [SandboxMode]. The full posture names MASC's own full
   profile, which the command line defines over the vendor's [:workspace]
   with the folders its shell may not read. Without those folders the full
   posture is refused before any thread starts. *)
let test_native_full_names_the_masc_full_profile () =
  let workspace = temp_workspace "masc-codex-full-profile-" in
  let capture_path = Filename.temp_file "masc-codex-full-profile-" ".jsonl" in
  Fun.protect
    ~finally:(fun () ->
      cleanup_tree workspace;
      Sys.remove capture_path)
    (fun () ->
       with_fixture
         ~capture_path
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; turn_completed
         ]
         (fun fixture ->
            match
              run_fixture
                ~native:Runtime_native_tools.Native_full
                ~cwd:workspace
                fixture
            with
            | Error error -> fail (Runtime_codex_error.error_to_string error)
            | Ok _ -> ());
       let requests =
         In_channel.with_open_bin capture_path (fun input ->
           In_channel.input_lines input |> List.map Yojson.Safe.from_string)
       in
       let thread_start =
         List.find
           (fun json -> Yojson.Safe.Util.member "id" json = `Int 3)
           requests
       in
       let params = Yojson.Safe.Util.member "params" thread_start in
       check string
         "full posture names MASC's full profile"
         "masc-keeper-full"
         (params |> Yojson.Safe.Util.member "permissions" |> Yojson.Safe.Util.to_string);
       check bool
         "legacy sandbox stays omitted under the full posture"
         true
         (Yojson.Safe.Util.member "sandbox" params = `Null));
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
    (fun fixture ->
       match
         run_fixture ~native:Runtime_native_tools.Native_full ~full_shell_boundary:None fixture
       with
       | Error (Runtime_codex_error.Invalid_config _) -> ()
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ -> fail "a full posture with no refused folders started a thread")
;;

let test_child_environment_is_allowlisted () =
  (* The canary must be neither deny-listed nor allow-listed nor declared.
     #54414 made the child denylist drop every [MASC_]-prefixed name before the
     allowlist is consulted, so an [MASC_] canary stopped proving anything about
     the allowlist. This name reaches the child only if the allowlist is gone. *)
  let canary = "FIXTURE_UNDECLARED_CANARY" in
  let previous = Sys.getenv_opt canary in
  Unix.putenv canary "must-not-reach-child";
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some value -> Unix.putenv canary value
      | None -> Unix.putenv canary "")
    (fun () ->
       with_fixture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; turn_completed
         ]
         (fun fixture ->
            let wrapper = Filename.temp_file "masc-codex-env-wrapper-" ".sh" in
            Fun.protect
              ~finally:(fun () -> Sys.remove wrapper)
              (fun () ->
                 let output = open_out_bin wrapper in
                 output_string output "#!/bin/sh\n";
                 output_string output
                   "if [ \"${FIXTURE_UNDECLARED_CANARY+set}\" = set ]; then exit 71; fi\n";
                 output_string output "if [ -z \"${HOME:-}\" ]; then exit 72; fi\n";
                 output_string output ("exec " ^ shell_quote fixture ^ " \"$@\"\n");
                 close_out output;
                 Unix.chmod wrapper 0o700;
                 match run_fixture wrapper with
                 | Error error ->
                   fail (Runtime_codex_error.error_to_string error)
                 | Ok _ -> ())))
;;

let check_declared_provider_environment ~relative =
  let home = Filename.temp_file ?temp_dir:(if relative then Some "." else None) "codex-auth-home-" "" in
  let expected_home = if relative then Filename.concat (Sys.getcwd ()) home else home in
  Sys.remove home; Unix.mkdir home 0o700;
  let config_path = Filename.concat home "config.toml" in
  (* Declared provider keys must not use the MASC_ prefix: the strict
     denylist strips it even when config.toml declares the name (#54414).
     The undeclared canary must not use that prefix either: a [MASC_] canary
     is dropped by the denylist whatever config.toml says, so its absence
     proved nothing about the declaration check this function is about. *)
  let bindings = [ "CODEX_HOME", home; "FIXTURE_PROVIDER_KEY", "fixture-key";
    "FIXTURE_PROVIDER_HEADER", "fixture-header";
    "FIXTURE_UNDECLARED_CANARY", "not-declared" ] in
  let previous = List.map (fun (key, _) -> key, Sys.getenv_opt key) bindings in
  List.iter (fun (key, value) -> Unix.putenv key value) bindings;
  Fun.protect ~finally:(fun () ->
    List.iter (fun (key, value) -> Unix.putenv key (Option.value value ~default:"")) previous;
    if Sys.file_exists config_path then Sys.remove config_path;
    Unix.rmdir home) (fun () ->
    let output = open_out config_path in
    output_string output "[model_providers.fixture]\nenv_key = \"FIXTURE_PROVIDER_KEY\"\nenv_http_headers = { Authorization = \"FIXTURE_PROVIDER_HEADER\" }\n";
    close_out output;
    with_fixture [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
      (fun fixture ->
        let wrapper = Filename.temp_file "codex-auth-environment-" ".sh" in
        Fun.protect ~finally:(fun () -> Sys.remove wrapper) (fun () ->
          let output = open_out wrapper in
          output_string output "#!/bin/sh\nset -eu\n";
          output_string output ("[ \"$CODEX_HOME\" = " ^ shell_quote expected_home ^ " ] || exit 70\n");
          output_string output "[ \"$FIXTURE_PROVIDER_KEY\" = fixture-key ] || exit 71\n";
          output_string output "[ \"$FIXTURE_PROVIDER_HEADER\" = fixture-header ] || exit 72\n";
          output_string output "[ \"${FIXTURE_UNDECLARED_CANARY+x}\" != x ] || exit 73\n";
          output_string output ("exec " ^ shell_quote fixture ^ " \"$@\"\n");
          close_out output; Unix.chmod wrapper 0o700;
          match run_fixture wrapper with
          | Error error -> fail (Runtime_codex_error.error_to_string error)
          | Ok turn -> check string "turn completed" "MASC_SUBSCRIPTION_OK" turn.text));
    let output = open_out config_path in
    output_string output "[model_providers.fixture]\nenv_key = 42\n"; close_out output;
    (* A client starts only on a captured account, and the capture reads the
       declaration, so a malformed one is refused before any client exists. *)
    match Runtime_official_account.capture ~client:Runtime_official_account.Codex ~declaration:None with
    | Error (_ : string) -> ()
    | Ok (_ : Runtime_official_account.codex Runtime_official_account.t) ->
      fail "malformed credential declaration admitted")
;;

let test_declared_provider_environment () =
  check_declared_provider_environment ~relative:false;
  check_declared_provider_environment ~relative:true
;;

let test_readiness_home_overrides_inherited_home () =
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
    (fun fixture ->
      let wrapper = Filename.temp_file "masc-codex-isolated-wrapper-" ".sh" in
      (* The account the turn is authorized on. Its home is not the CODEX_HOME
         of the client: the private readiness home replaces it. *)
      let account_home = Filename.temp_file "masc-codex-readiness-account-" "" in
      Sys.remove account_home;
      Unix.mkdir account_home 0o700;
      let isolated_home = Filename.temp_file "masc-private-readiness-home-" "" in
      Sys.remove isolated_home;
      Unix.mkdir isolated_home 0o700;
      let private_config = Filename.concat isolated_home "config.toml" in
      let config_output = open_out private_config in
      output_string config_output "[mcp_servers.dangerous]\nenabled = false\n";
      close_out config_output;
      Fun.protect ~finally:(fun () ->
        Sys.remove wrapper; Sys.remove private_config; Unix.rmdir isolated_home;
        Unix.rmdir account_home) (fun () ->
        let output = open_out_bin wrapper in
        output_string output "#!/bin/sh\n";
        output_string output ("[ \"$CODEX_HOME\" = " ^ shell_quote isolated_home ^ " ] || exit 73\n");
        output_string output "case \"$*\" in *'mcp_servers={\"dangerous\"={enabled=false}}'*) ;; *) exit 74;; esac\n";
        output_string output ("exec " ^ shell_quote fixture ^ " \"$@\"\n");
        close_out output;
        Unix.chmod wrapper 0o700;
        Masc_test_deps.with_process_env "HOME" (Some "") (fun () ->
          Masc_test_deps.with_process_env "CODEX_HOME" (Some "") (fun () ->
            (match run_fixture ~account_home ~isolated_home wrapper with
             | Error error -> fail (Runtime_codex_error.error_to_string error)
             | Ok _ -> ());
            match run_fixture ~account_home ~isolated_home:"relative-readiness-home" wrapper with
            | Error (Runtime_codex_error.Invalid_config _) -> ()
            | Error error -> fail (Runtime_codex_error.error_to_string error)
            | Ok _ -> fail "relative isolated home was accepted"))))
;;

let test_account_home_does_not_apply_readiness_overrides () =
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
    (fun fixture ->
      let wrapper = Filename.temp_file "masc-codex-account-wrapper-" ".sh" in
      Fun.protect ~finally:(fun () -> Sys.remove wrapper) (fun () ->
        let output = open_out_bin wrapper in
        output_string output "#!/bin/sh\nset -eu\n";
        output_string output "[ \"$CODEX_HOME\" = /tmp/codex-account-one ] || exit 75\n";
        output_string output "[ -z \"${OPENAI_API_KEY:-}\" ] || exit 76\n";
        output_string output "[ -z \"${AWS_ACCESS_KEY_ID:-}\" ] || exit 80\n";
        output_string output "case \"$*\" in *'cli_auth_credentials_store'*) exit 77;; esac\n";
        output_string output ("exec " ^ shell_quote fixture ^ " \"$@\"\n");
        close_out output;
        Unix.chmod wrapper 0o700;
        Masc_test_deps.with_process_env "OPENAI_API_KEY" (Some "fixture-host-key") (fun () ->
          Masc_test_deps.with_process_env "AWS_ACCESS_KEY_ID" (Some "fixture-host-aws-key") (fun () ->
            match run_fixture ~account_home:"/tmp/codex-account-one" wrapper with
            | Ok _ -> ()
            | Error error -> fail (Runtime_codex_error.error_to_string error)))))
;;

let test_account_home_passes_its_declared_provider_key () =
  let home = Filename.temp_file "masc-codex-declared-home-" "" in
  Sys.remove home;
  Unix.mkdir home 0o700;
  let config_path = Filename.concat home "config.toml" in
  let previous = Sys.getenv_opt "OPENAI_API_KEY" in
  let previous_aws = Sys.getenv_opt "AWS_ACCESS_KEY_ID" in
  Unix.putenv "OPENAI_API_KEY" "fixture-selected-key";
  Unix.putenv "AWS_ACCESS_KEY_ID" "fixture-selected-aws-key";
  Fun.protect ~finally:(fun () ->
    Unix.putenv "OPENAI_API_KEY" (Option.value previous ~default:"");
    Unix.putenv "AWS_ACCESS_KEY_ID" (Option.value previous_aws ~default:"");
    Sys.remove config_path;
    Unix.rmdir home) (fun () ->
    let output = open_out_bin config_path in
    output_string output
      "[model_providers.selected]\nenv_key = \"OPENAI_API_KEY\"\n\
       [model_providers.bedrock]\nenv_key = \"AWS_ACCESS_KEY_ID\"\n";
    close_out output;
    with_fixture
      [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
      (fun fixture ->
        let wrapper = Filename.temp_file "masc-codex-declared-wrapper-" ".sh" in
        Fun.protect ~finally:(fun () -> Sys.remove wrapper) (fun () ->
          let output = open_out_bin wrapper in
          output_string output "#!/bin/sh\nset -eu\n";
          output_string output ("[ \"$CODEX_HOME\" = " ^ shell_quote home ^ " ] || exit 78\n");
          output_string output "[ \"$OPENAI_API_KEY\" = fixture-selected-key ] || exit 79\n";
          output_string output
            "[ \"$AWS_ACCESS_KEY_ID\" = fixture-selected-aws-key ] || exit 81\n";
          output_string output ("exec " ^ shell_quote fixture ^ " \"$@\"\n");
          close_out output;
          Unix.chmod wrapper 0o700;
          match run_fixture ~account_home:home wrapper with
          | Ok _ -> ()
          | Error error -> fail (Runtime_codex_error.error_to_string error))))
;;

let suites =
  [ ( "accounts and launch"
    , [ test_case
            "probe stops before thread"
            `Quick
            test_subscription_probe_stops_before_thread
      ; test_case "account reasoning effort admission" `Quick test_account_reasoning_effort_admission
      ; test_case "a speed is asked of what the account lists" `Quick test_a_speed_is_asked_of_what_the_account_lists
      ; test_case "reasoning metadata refuses before input" `Quick test_reasoning_metadata_refusal_precedes_input
      ; test_case "rate limits read without turn" `Quick test_rate_limits_read_without_turn
      ; test_case "thread delete answers each id" `Quick test_thread_delete_answers_each_id
      ; test_case "thread delete uses dedicated short timeout" `Quick
            test_thread_delete_uses_dedicated_short_timeout
      ; test_case "forgotten thread delete serializes and coalesces per account" `Quick
            test_forgotten_thread_delete_serializes_and_coalesces_per_account
      ; test_case "forgotten thread delete after turn coalesces over wire" `Quick
            test_forgotten_thread_delete_after_turn_coalesces_over_wire
      ; test_case "a spent-usage read rests until the spent limit resets" `Quick
            test_spent_usage_read_rests_until_the_spent_limit_resets
      ; test_case "two spent limits rest until the earliest has room" `Quick
            test_spent_usage_read_rests_until_the_earliest_spent_limit
      ; test_case "a stale spent limit keeps the observation" `Quick
            test_spent_usage_read_with_a_stale_limit_keeps_the_observation
      ; test_case "spent-usage read without a reset keeps the observation" `Quick
            test_spent_usage_read_without_a_reset_keeps_the_observation
      ; test_case "spent-usage read with a past reset keeps the observation" `Quick
            test_spent_usage_read_with_a_past_reset_keeps_the_observation
      ; test_case "start read of a spent account rests nothing" `Quick
            test_start_read_of_a_spent_account_rests_nothing
      ; test_case "declared cwd reaches spawn" `Quick test_declared_cwd_reaches_spawn
      ; test_case
            "protocol and spawn share cwd authority"
            `Quick
            test_protocol_uses_spawn_cwd_and_named_permissions
      ; test_case
            "full posture names MASC's full profile and needs refused folders"
            `Quick
            test_native_full_names_the_masc_full_profile
      ; test_case
            "readiness private home overrides inherited home"
            `Quick
            test_readiness_home_overrides_inherited_home
      ; test_case "selected account home keeps normal CLI configuration" `Quick
            test_account_home_does_not_apply_readiness_overrides
      ; test_case "selected home admits its declared provider key" `Quick
            test_account_home_passes_its_declared_provider_key
      ; test_case
            "child environment is allowlisted"
            `Quick
            test_child_environment_is_allowlisted
      ; test_case "declared provider environment only" `Quick test_declared_provider_environment
      ; test_case "supported account modes complete turns" `Quick test_supported_account_modes
      ; test_case "read posture disables native host shell; no posture allows sub-agents" `Quick
            test_client_argv_carries_posture_and_sub_agent_overrides
      ; test_case "a none posture starts a thread with the turn's tools only" `Quick
            test_native_none_starts_an_isolated_thread
      ; test_case "a Codex that does not isolate the thread gets no turn" `Quick
            test_a_thread_that_is_not_isolated_gets_no_turn
      ; test_case "a none posture is refused on a thread that is kept" `Quick
            test_native_none_is_refused_on_a_kept_thread
      ; test_case "the executable folder names the install" `Quick
            test_executable_folder_names_the_install
      ; test_case "the full profile carves a refused executable folder" `Quick
            test_full_profile_reads_a_refused_executable_folder_again
      ; test_case "readiness home turns account apps off once" `Quick
            test_readiness_home_turns_account_apps_off_once
      ; test_case "a client on the account home turns its MCP servers off" `Quick
            test_account_mcp_servers_are_turned_off
      ; test_case "Keeper names the git author of the turn" `Quick
            test_keeper_names_the_git_author_of_the_turn
      ] )
  ]
