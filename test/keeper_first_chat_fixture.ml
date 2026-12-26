(* A new Keeper has no pending turn or supervisor sweep to help it. Only
   the model is a loopback peer. The real Owner must run the saved role
   and return this answer on the connection which submitted the question. *)
open Alcotest
open Masc

let instructions = "Compare both receipts.\nKeep their sources."
let question = "Do receipts R51 and R52 show the same total?"
let answer = "The totals on R51 and R52 agree."
let model = "test-model"
let max_context = 400_000

let create_state ~sw ~env ~base_path =
  let previous = Eio_context.snapshot_state () in
  let catalog = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () ->
    Eio_context.restore_state previous;
    Llm_provider.Catalog_snapshot.publish catalog);
  Masc_test_deps.init_eio_clock ~sw env;
  Eio_context.set_env env;
  (match Runtime_agent_execution_runtime.initialize
           ~sw ~domain_mgr:env#domain_mgr ~domain_count:1 with
   | Ok () -> ()
   | Error error -> fail (Runtime_agent_execution_runtime.initialization_error_to_string error));
  Keeper_tool_call_log.init ~base_path ();
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  Prompt_defaults.init ();
  Masc_test_deps.init_unified_tool_registry ();
  let source = Printf.sprintf {|
[[models]]
model_id = %S
provider_name = "fixture"
base = "openai_chat"
max_context_tokens = %d
max_output_tokens = 256
supports_tools = true
supports_native_streaming = false
|} model max_context in
  (match Llm_provider.Model_catalog.of_toml_string ~source:"first-chat" source with
   | Error detail -> fail detail
   | Ok models ->
     Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models)));
  Mcp_server.create_state_eio ~sw ~proc_mgr:env#process_mgr ~fs:env#fs
    ~clock:env#clock ~mono_clock:env#mono_clock ~net:env#net ~base_path
;;

let start_provider ~sw ~net ~clock =
  let message = `Assoc [ "role", `String "assistant"; "content", `String answer ] in
  let response =
    `Assoc [ "id", `String "first-chat"; "model", `String model
           ; "choices", `List [ `Assoc [ "index", `Int 0; "message", message
                                      ; "finish_reason", `String "stop" ] ]
           ; "usage", `Assoc [ "prompt_tokens", `Int 10; "completion_tokens", `Int 4
                             ; "total_tokens", `Int 14 ] ]
  in
  Exact_output_fixture.start_server ~sw ~net ~clock
    (Exact_output_fixture.Reply (Yojson.Safe.to_string response))
;;

let check_request provider =
  let open Yojson.Safe.Util in
  let has_text messages role text =
    let contains value = Option.is_some (String_util.find_substring value text) in
    List.exists (fun message ->
      member "role" message = `String role &&
      match member "content" message with
      | `String value -> contains value
      | `List blocks -> List.exists contains (filter_string (filter_member "text" blocks))
      | _ -> false) messages
  in
  let for_this_question body =
    let request = Yojson.Safe.from_string body in
    let messages = request |> member "messages" |> to_list in
    if has_text messages "user" question then Some (request, messages) else None
  in
  match List.filter_map for_this_question (Exact_output_fixture.request_bodies provider) with
  | [ request, messages ] ->
    check string "the declared runtime was used" model (request |> member "model" |> to_string);
    check bool "the first model request carries both lines of the saved role" true
      (has_text messages "system" instructions)
  | requests -> failf "the model got the first question %d times" (List.length requests)
;;

let check_events ~keeper_name ~request_id events =
  let open Yojson.Safe.Util in
  let field obj name = obj |> member name |> to_string in
  let ids obj =
    check string "same Keeper" ("keeper:" ^ keeper_name) (field obj "threadId");
    check string "same run" ("keeper-operation-run-" ^ request_id) (field obj "runId")
  in
  let step event =
    let metadata () = event |> member "metadata" |> member "masc" in
    match field event "type" with
    | "RUN_STARTED" ->
      ids event;
      check string "accepted the submitted request" request_id (field (metadata ()) "operationId");
      Some "accepted"
    | "CUSTOM" ->
      (match field event "name" with
       | "masc.KEEPER_TURN_STARTED" -> ids (metadata ()); Some "started"
       | "masc.KEEPER_REPLY_DETAILS" ->
         ids (metadata ());
         let details = member "value" event in
         check string "first answer" answer (field details "reply");
         check string "visible to the caller" "visible_reply" (field details "turn_outcome");
         Some "answered"
       | "masc.KEEPER_TURN_FINISHED" -> ids (metadata ()); Some "finished"
       | "masc.KEEPER_TURN_FAILED" -> fail "the first turn failed"
       | _ -> None)
    | "RUN_FINISHED" ->
      ids event;
      check string "successful outcome" "success" (field (member "outcome" event) "type");
      Some "settled"
    | "RUN_ERROR" -> failf "the first run failed (%s)" (Yojson.Safe.to_string (member "code" event))
    | _ -> None
  in
  check (list string) "one visible reply on the first connection, before settlement"
    [ "accepted"; "started"; "answered"; "finished"; "settled" ]
    (List.filter_map step events)
;;
