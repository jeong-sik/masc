(** The real package and MCP descriptors pass the host's own schema and Hook
    validators. Model responses remain scripted; no provider or ledger runs. *)
open Alcotest
open Masc
module Json = Yojson.Safe.Util
module Hooks = Lane_addon_tool_hooks
module F = Exact_output_fixture
let () =
  Mirage_crypto_rng_unix.use_default ();
  Prompt_defaults.init ();
  Prompt_registry.set_markdown_dir "../config/prompts"
let member = Json.member
let unwrap = function Ok value -> value | Error detail -> fail detail
let call name arguments = `Assoc ["method", `String "tools/call";
  "params", `Assoc ["name", `String name; "arguments", arguments]]
let admitted arguments = call "lane_call" (`Assoc ["tool", `String "candle_appraise";
  "arguments", arguments; "caller", `Assoc ["kind", `String "operator"]])
let intent =
  let grade = match Candle_grade.of_string "medium" with
    | Some grade -> grade | None -> fail "the fixture grade is invalid" in
  let question = Candle_appraisal_intent.question
    ~appraiser:{Candle_appraisal_intent.installation="candle-appraiser";package="candle-appraiser"}
    ~identity:{Candle_appraisal.goal_id="goal-original";
      request_id="payout-original";verification_run_id="proof-original"}
    ~prompt:"Judge only the captured goal."
    (Candle_appraisal.Grade {goal={title="Original goal";measure=Goal_measure_fixture.measure;procedure="read the fixture"};
      grades=[grade,"Connected feature"]}) |> unwrap in
  Candle_appraisal_intent.attempt question 0
let submit = Candle_appraisal_intent.submit_arguments intent
let read = Candle_appraisal_intent.read_arguments intent
(* The built masc-addon-worker, which test/dune copies beside this executable. *)
let worker state = [Filename.concat (Filename.dirname Sys.executable_name) "masc-addon-worker";
  "candle-appraiser"; "--state-dir"; state]
let initialize = `Assoc ["method", `String "initialize"; "params", `Assoc [
  "protocolVersion", `String "2025-06-18"; "capabilities", `Assoc [];
  "clientInfo", `Assoc ["name", `String "contract-test"; "version", `String "1"]]]
let answer = `Assoc ["status", `String "answered";
  "output", `Assoc ["grade", `String "medium"]; "slot", `String "scripted-original"]

let test_real_package_contract () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init ~cwd_default:(Eio.Stdenv.cwd env)
    ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
    let package = Lane_addon_manifest.load ~path:"../addons/candle-appraiser/lane.toml"
      |> Result.map_error Lane_addon_manifest.error_to_string |> unwrap in
    let state = Filename.temp_dir "candle-host-contract-" "" in
    Fun.protect ~finally:(fun () -> Fs_compat.remove_tree state) (fun () ->
      let operations = [
        initialize;
        `Assoc ["method", `String "tools/list"];
        admitted submit; call "lane_host_requests" (`Assoc []);
        call "lane_host_result" (`Assoc ["request_id", `String (Candle_appraisal_intent.request_id intent); "result", answer]);
        admitted read; call "lane_host_requests" (`Assoc [])] in
      let stdin_content = List.mapi (fun index operation ->
        let fields = Json.to_assoc operation in
        Yojson.Safe.to_string (`Assoc (["jsonrpc", `String "2.0";
          "id", `Int (index + 1)] @ fields))) operations |> String.concat "\n" in
      let status, stdout, stderr = Process_eio.run_argv_with_stdin_and_status_split
        ~stdin_content:(stdin_content ^ "\n") (worker state) in
      (match status with Unix.WEXITED 0 -> ()
        | Unix.WEXITED code -> failf "worker exited %d: %s" code stderr
        | Unix.WSIGNALED signal | Unix.WSTOPPED signal -> failf "worker signal %d" signal);
      check string "no worker diagnostics" "" stderr;
      let replies = String.split_on_char '\n' stdout |> List.filter (fun s -> s <> "")
        |> List.map Yojson.Safe.from_string in
      let result index = member "result" (List.nth replies index) in
      let tools = member "tools" (result 1) |> Json.to_list
        |> List.map (fun raw -> Mcp_protocol.Mcp_types.tool_of_yojson raw |> unwrap) in
      let tool = match List.find_opt (fun (tool : Mcp_protocol.Mcp_types.tool) ->
        tool.name = "candle_appraise") tools with
        | Some tool -> tool | None -> fail "the real worker did not advertise its tool" in
      let hooks = Hooks.prepare ~hooks:package.tool_hooks tool |> unwrap in
      ignore (Hooks.before_call hooks submit |> unwrap);
      ignore (Hooks.before_call hooks read |> unwrap);
      List.iter (fun index ->
        let raw = result index in
        let reply = {(Mcp_protocol.Mcp_types.tool_result_of_text "actual worker response") with
          is_error = Some (member "isError" raw |> Json.to_bool);
          structured_content = Some (member "structuredContent" raw)} in
        check bool "the worker answered successfully" false (reply.is_error = Some true);
        ignore (Hooks.after_call hooks reply |> unwrap)) [2; 5];
      let pending = member "structuredContent" (result 3) |> member "requests" |> Json.to_list in
      (match pending with
       | [pending] ->
         let request = Lane_addon_exact.request_of_json pending |> unwrap in
         let output = List.find (fun (output : Lane_addon_types.exact_output) ->
           output.name = "grade") package.exact_outputs in
         ignore (Lane_addon_exact.schema_for_request ~output request |> unwrap);
         ignore (Lane_addon_exact.validate_answer ~output request (member "output" answer) |> unwrap)
       | _ -> fail "the original request must remain listed until terminal delivery");
      ignore (Candle_appraisal.decode (Candle_appraisal_intent.request intent)
        (member "output" answer) |> unwrap);
      check bool "the terminal answer is no longer dispatched" true
        (member "requests" (member "structuredContent" (result 6)) = `List [])))

(* The real stdio worker behind the Add-on port. It is started anew at every
   RPC, so whatever it knows is on disk. *)
type worker =
  { rpc : Yojson.Safe.t -> Yojson.Safe.t
  ; port : arguments:Yojson.Safe.t ->
      (Mcp_protocol.Mcp_types.tool_result, Lane_addon_exports.tool_call_error) result
  ; submitted : int ref }
let real_worker (package : Lane_addon_types.package) ~base_path =
  let state = Filename.concat base_path "worker" in
  Fs_compat.mkdir_p state;
  let rpc operation =
    let input = List.mapi (fun index operation -> Yojson.Safe.to_string
        (`Assoc (["jsonrpc", `String "2.0"; "id", `Int index] @ Json.to_assoc operation)) ^ "\n")
      [initialize; operation] |> String.concat "" in
    let status, stdout, stderr = Process_eio.run_argv_with_stdin_and_status_split
      ~stdin_content:input (worker state) in
    (match status with Unix.WEXITED 0 -> ()
     | Unix.WEXITED code -> failf "worker exited %d: %s" code stderr
     | Unix.WSIGNALED signal | Unix.WSTOPPED signal -> failf "worker signal %d" signal);
    check string "no worker diagnostics" "" stderr;
    match String.split_on_char '\n' (String.trim stdout) with
    | [_; reply] -> Json.member "result" (Yojson.Safe.from_string reply)
    | replies -> failf "expected two replies, got %d" (List.length replies) in
  let tool = rpc (`Assoc ["method", `String "tools/list"])
    |> member "tools" |> Json.to_list
    |> List.map (fun raw -> Mcp_protocol.Mcp_types.tool_of_yojson raw |> unwrap)
    |> List.find (fun (tool : Mcp_protocol.Mcp_types.tool) -> tool.name = "candle_appraise") in
  let hooks = Hooks.prepare ~hooks:package.tool_hooks tool |> unwrap in
  let submitted = ref 0 in
  let port ~arguments =
    ignore (Hooks.before_call hooks arguments |> unwrap);
    if Json.(member "kind" arguments = `String "submit") then incr submitted;
    let reply = rpc (admitted arguments) |> Mcp_protocol.Mcp_types.tool_result_of_yojson |> unwrap in
    ignore (Hooks.after_call hooks reply |> unwrap);
    Ok reply in
  {rpc;port;submitted}
let listed worker = worker.rpc (call "lane_host_requests" (`Assoc []))
  |> member "structuredContent" |> member "requests" |> Json.to_list
let deliver worker ~request_id final =
  let delivered = worker.rpc (call "lane_host_result" (`Assoc ["request_id", `String request_id;
    "result", Lane_addon_exact.final_to_json final])) in
  check bool "host result is retained" true Json.(to_bool (member "accepted" (member "structuredContent" delivered)))

(* The production consumer over that worker. *)
let consumer (package : Lane_addon_types.package) worker ~base_path ~store ~installation_id ~slot_endings
    registry why ~identity request =
  let retain ~request_id ~request = Lane_addon_tool_request_owner.retain ~store
    ~scope:"candle-appraisals" ~request_id ~installation_id
    ~package_id:package.id ~tool:"candle_appraise" ~summary:`Null ~request
    |> Result.map_error (fun error -> Lane_addon_exports.Unavailable (Lane_addon_tool_request_owner.error_to_string error)) in
  let asked ~request_id_at =
    Lane_addon_tool_request_owner.load_chain ~store ~scope:"candle-appraisals" ~request_id_at
    |> Result.map List.length |> Result.map_error Lane_addon_tool_request_owner.error_to_string in
  Server_candle_appraiser.For_testing.run ~registry ~base_path
    ~appraiser:{Candle_appraisal_intent.installation=installation_id;package=package.id} ~asked ~retain
    ~call:worker.port ~slot_endings why ~identity request

(* The production server consumer must recover the same disk-backed intent; only
   provider judgment is scripted. *)
let test_real_worker_resumes_the_server_consumer () =
  Eio_main.run @@ fun env ->
  Masc_test_deps.init_eio_clock env;
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init ~cwd_default:(Eio.Stdenv.cwd env)
    ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:(fun () -> Process_eio.reset_for_testing (); Fs_compat.clear_fs ()) (fun () ->
    let package = Lane_addon_manifest.load ~path:"../addons/candle-appraiser/lane.toml"
      |> Result.map_error Lane_addon_manifest.error_to_string |> unwrap in
    let base_path = Filename.temp_dir "candle-server-worker-" "" in
    Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
      let worker = real_worker package ~base_path in
      let registry_path = Filename.concat base_path "runs.jsonl" in
      let registry = Exact_lane_run_registry.create ~path:registry_path () in
      let identity : Candle_appraisal.identity = {goal_id="server-original";request_id="payout-original";
        verification_run_id="proof-original"} in
      let store = Lane_addon_store.create ~root:(Filename.concat base_path "request-ownership") in
      let run registry = consumer package worker ~base_path ~store ~installation_id:"original-installation"
        ~slot_endings:(fun _ -> fail "an answered question has no refusal to explain")
        registry Candle_payout_laws.Pulse ~identity (Candle_appraisal_intent.request intent) in
      (match run registry with
       | Error (Candle_appraisal.Transport_unavailable _) -> ()
       | Ok _ | Error (Candle_appraisal.Asked_again _ | Candle_appraisal.Invalid_response _
           | Candle_appraisal.Execution_rejected _ | Candle_appraisal.Judgment_refused _) ->
         fail "the real worker must retain pending before host delivery");
      let original = match listed worker with
        | [original] -> Lane_addon_exact.request_of_json original |> unwrap
        | _ -> fail "exactly the original Grade must be pending" in
      let output = List.find (fun (output : Lane_addon_types.exact_output) -> output.name = "grade") package.exact_outputs in
      let checked = Lane_addon_exact.validate_answer ~output original (member "output" answer) |> unwrap in
      deliver worker ~request_id:original.request_id (Lane_addon_exact.Call_final (Lane_addon_exact.Answered {
        output=checked;answered_by=Lane_addon_exact.Slot "scripted-original";usage=None}));
      let returned = match run (Exact_lane_run_registry.replay registry_path) with
        | Ok returned -> returned | Error error -> fail (Candle_appraisal.error_to_string error) in
      check string "consumer trace retains the original intent" original.request_id returned.trace.run_id;
      check string "consumer trace retains the actual slot" "scripted-original" returned.trace.slot_id;
      check int "worker restarts do not cause a second submit" 1 !(worker.submitted);
      check bool "terminal original is not dispatched again" true (listed worker = [])))

(* A lane with an HTTP slot and an official client. The HTTP slot refuses every
   question. The worker is given one refusal whatever the client did, and only
   the host's proof of the walk says what the client did. *)
let test_a_question_that_one_slot_took_is_asked_again () =
  let base_path = Filename.temp_dir "candle-two-slots-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  F.with_official_client_runtimes @@ fun () ->
  Eio_main.run @@ fun env ->
  Masc_test_deps.init_eio_clock env;
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init ~cwd_default:(Eio.Stdenv.cwd env)
    ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:(fun () -> Process_eio.reset_for_testing (); Fs_compat.clear_fs ()) @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env in
  Eio_context.with_test_env ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw @@ fun () ->
  let package = Lane_addon_manifest.load ~path:"../addons/candle-appraiser/lane.toml"
    |> Result.map_error Lane_addon_manifest.error_to_string |> unwrap in
  let declaration_id = "candle-appraiser" in
  let http = F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ ->
    `Bad_request, {|{"error":{"message":"fixture refusal","type":"invalid_request_error"}}|})) in
  ignore (F.publish_registry ~lane_id:(declaration_id ^ "/grade") ~slot_ids:["http"]
    ~official_clients:[F.cli_primary_runtime]
    (F.resolver_snapshot ~source:base_path [{F.id="http";base_url=http.base_url}])
    : Runtime_exact_output_registry.t);
  let client = ref (Ok {|{"title":"not a grade"}|}) in
  let runner = Server_lane_addon_exact.For_testing.runner ~base_path
    ~cli_runner:(fun ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ -> !client) in
  let store = Lane_addon_store.create ~root:(Filename.concat base_path "lane-addons") in
  let worker = real_worker package ~base_path in
  let registry = Exact_lane_run_registry.create () in
  let ask goal_id why = consumer package worker ~base_path ~store
    ~installation_id:Lane_addon_tool_request_owner.(installation_id (Configuration declaration_id))
    ~slot_endings:(Server_candle_appraiser.For_testing.slot_endings ~store)
    registry why ~identity:{Candle_appraisal.goal_id;request_id="payout";verification_run_id="proof"}
    (Candle_appraisal_intent.request intent) in
  (* What the host does with the one request that the worker lists. *)
  let serve () = match listed worker with
    | [original] ->
      let request = Lane_addon_exact.request_of_json original |> unwrap in
      (match Lane_addon_exact.run ~store ~declaration_id ~package ~runner request |> unwrap with
       | Lane_addon_exact.Final final ->
         deliver worker ~request_id:request.request_id final;
         Lane_addon_exact.final_status final
       | Lane_addon_exact.Not_final reason -> fail (Lane_addon_exact.not_final_reason reason))
    | _ -> fail "one attempt must be open" in
  let waits what = function
    | Error (Candle_appraisal.Transport_unavailable _ | Candle_appraisal.Asked_again _) -> ()
    | Ok _ | Error (Candle_appraisal.Invalid_response _ | Candle_appraisal.Execution_rejected _
        | Candle_appraisal.Judgment_refused _) -> fail what in
  waits "the question is handed over" (ask "one-slot-took-it" Candle_payout_laws.Event);
  check string "the worker is told of the refusal alone" "input_refused" (serve ());
  (match ask "one-slot-took-it" Candle_payout_laws.Pulse with
   | Error (Candle_appraisal.Execution_rejected _) -> ()
   | Ok _ | Error (Candle_appraisal.Transport_unavailable _ | Candle_appraisal.Asked_again _
       | Candle_appraisal.Invalid_response _ | Candle_appraisal.Judgment_refused _) ->
     fail "a question that the client took is a lost judgment");
  waits "the next event asks again" (ask "one-slot-took-it" Candle_payout_laws.Event);
  check int "under a request of its own" 2 !(worker.submitted);
  client := Ok {|{"grade":"medium"}|};
  check string "the client answers the second time" "answered" (serve ());
  (match ask "one-slot-took-it" Candle_payout_laws.Pulse with
   | Ok answer -> check string "the answer is used" F.cli_primary_runtime answer.trace.slot_id
   | Error error -> fail (Candle_appraisal.error_to_string error));
  client := Error (Official_client_oneshot.Claude_failure (Runtime_claude_error.Context_window_exceeded
    {message="fixture overflow";tool_effect_attempted=false;response_emitted=false}));
  waits "another question is handed over" (ask "both-refused" Candle_payout_laws.Event);
  check string "both slots refuse it" "input_refused" (serve ());
  (match ask "both-refused" Candle_payout_laws.Event with
   | Error (Candle_appraisal.Judgment_refused _) -> ()
   | Ok _ | Error (Candle_appraisal.Transport_unavailable _ | Candle_appraisal.Asked_again _
       | Candle_appraisal.Invalid_response _ | Candle_appraisal.Execution_rejected _) ->
     fail "a question that every slot refused is not asked again");
  check int "and nothing more is submitted" 3 !(worker.submitted)

let () = run "Candle actual package/host contract"
  ["contract", [
    test_case "manifest, advertised Hooks and retained answer" `Quick test_real_package_contract;
    test_case "real worker restarts resume the production consumer" `Quick test_real_worker_resumes_the_server_consumer;
    test_case "a question that one slot took is asked again" `Quick test_a_question_that_one_slot_took_is_asked_again]]
