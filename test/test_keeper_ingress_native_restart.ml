(* Real Owner -> Keeper_turn -> Keeper_agent_run. The HTTP peer is a provider
   fixture, not the server ingress. The in-process constitution tool performs
   the durable effect; no guest sandbox is acquired. The empty-terminal case
   additionally follows the same message through durable Owner settlement. In
   the approved case the message stops for a person's review first, and the
   server stops after the call that the review allowed. In the terminal case
   the process dies after the run answered and before the Owner heard of it,
   so the message runs again. *)
open Alcotest
open Masc
module Native = Keeper_direct_native_continuation
module Registry = Keeper_owner_registry
module Checkpoint = Keeper_checkpoint_store
module Projection = Agent_core.Agent.Execution_projection

type cut = Settled_result | Returned_turn
type resume_proof =
  { original_call : Keeper_native_call.t
  ; canonical_result : Agent_core.Types.content_block
  }
let cut_name = function Settled_result -> "settled" | Returned_turn -> "terminal"
let exit_code = function Settled_result -> 86 | Returned_turn -> 87
let keeper_name = "ingress-native-proof"
let session_id = "ingress-native-session"
let model_id = "ingress-native-model"
let runtime_id = "fixture." ^ model_id
let tool_name = "keeper_constitution_write"
let load_id = "ingress-load-call"
let target_id = "ingress-article-call"
let goal = "Write the fixture norm into the constitution, then confirm it."
let article_text = "The original request owns this norm."
let speaker = Keeper_input_speaker.Person Keeper_input_speaker.Owner
let require label = function Ok value -> value | Error _ -> fail (label ^ " failed")
(* What the Keeper had saved when the message came: more than its turn reads.
   The turns closed after messages 100, 240 and 260, and the turn holds its
   history from message 240 on. *)
let saved_history = Closed_turns_fixture.exchanges ~session_id 130
let saved_turn_ends = [100; 240; 260]
let turn_reads_from = 240
let texts messages = List.map (fun (message : Agent_core.Types.message) ->
  Agent_core.Types.text_of_content message.content) messages
let operation_id = Keeper_chat_operation.Operation_id.of_string "ingress-native-operation"
  |> require "operation ID"
let source =
  let sender_keeper = Keeper_identity.Keeper_id.of_string keeper_name in
  let continuation_channel =
    match Keeper_continuation_channel.keeper ~keeper_name with
    | Ok route -> route | Error detail -> fail detail in
  (* The admission decoder (#55194) requires the v3 source schema with every
     strict field present, so the fixture uses the payload encoder itself. *)
  match Keeper_chat_operation_payload.source_to_json
          ~submitted_by:"original-owner"
          ~thread_id:("keeper:" ^ keeper_name) ~continuation_channel
          ~surface:Surface_ref.Agent ~channel:"agent" ~channel_user_id:""
          ~channel_user_name:"" ~channel_workspace_id:"" ~conversation_id:None
          ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
          ~sender_keeper ~user_row_origin:Keeper_chat_store.Needs_append with
  | Ok source -> source | Error detail -> fail detail
(* Admission (#55194) stores the source as canonical JSON (object keys
   sorted), so the Owner's claimed source matches the submitted source only
   in that canonical form. *)
let canonical_source =
  match Keeper_chat_operation.canonical_json_string source with
  | Ok encoded ->
    (match Yojson.Safe.from_string encoded with
     | decoded -> decoded
     | exception Yojson.Json_error detail -> fail detail)
  | Error detail -> fail detail
let original_input () =
  Keeper_chat_operation_payload.input_to_json ~message:goal ~user_blocks:[]
    ~turn_instructions:(Some "Preserve this original task.") ~surface_context:None ~attachments:[]
  |> Keeper_chat_operation.canonical_json |> require "original input"

let write path bytes = Out_channel.with_open_bin path (fun channel ->
  output_string channel bytes; flush channel; Unix.fsync (Unix.descr_of_out_channel channel))
let read path = In_channel.with_open_bin path In_channel.input_all
let record root name =
  let channel = open_out_gen [Open_wronly; Open_creat; Open_append; Open_binary]
      0o600 (Filename.concat root (name ^ ".events")) in
  Fun.protect ~finally:(fun () -> close_out_noerr channel) (fun () ->
    output_string channel "observed\n"; flush channel; Unix.fsync (Unix.descr_of_out_channel channel))
let lines path = if Sys.file_exists path then
    read path |> String.split_on_char '\n' |> List.filter (fun line -> line <> "") else []
let count root name = List.length (lines (Filename.concat root (name ^ ".events")))

(* Outside the Eio turn: stream the executable rather than allocating its
   entire image. Digestif's public API has no file-digest convenience call. *)
let executable_sha256 () =
  In_channel.with_open_bin Sys.executable_name (fun channel ->
    let buffer = Bytes.create Sys.io_buffer_size in
    let rec loop context = match input channel buffer 0 (Bytes.length buffer) with
      | 0 -> Agent_core_sha256.(get context |> to_hex)
      | size -> loop (Agent_core_sha256.feed_bytes context ~off:0 ~len:size buffer) in
    loop Agent_core_sha256.empty)

let emit_evidence ~root ~case ~executable_sha256 ~article_rows ~target_tool_log_rows =
  let json = `Assoc [
    "evidence", `String "keeper-ingress-native-restart";
    "case", `String case;
    "candidate_sha", (match Sys.getenv_opt "GITHUB_SHA" with
      | None -> `Null | Some sha -> `String sha);
    "executable_sha256", `String executable_sha256;
    "runtime_id", `String runtime_id;
    "provider_protocol", `String "loopback-openai-compatible-http";
    "scope", `String "Owner-to-admitted-Keeper-turn";
    "provider_calls", `Int (count root "provider");
    "ingress_calls", `Int (count root "ingress");
    "target_approval_calls", `Int (count root "approval");
    "target_ready_callbacks", `Int (count root "ready");
    "target_article_rows", `Int article_rows;
    "target_tool_log_rows", `Int target_tool_log_rows;
    "status", `String "all-assertions-passed"] in
  print_endline (Yojson.Safe.to_string json)

let response message finish_reason =
  Yojson.Safe.to_string (`Assoc ["id", `String "ingress-response"; "model", `String model_id;
    "choices", `List [`Assoc ["index", `Int 0; "message", message;
      "finish_reason", `String finish_reason]];
    "usage", `Assoc ["prompt_tokens", `Int 5; "completion_tokens", `Int 2; "total_tokens", `Int 7]])
let tool_response id name args = response (`Assoc ["role", `String "assistant"; "content", `Null;
  "tool_calls", `List [`Assoc ["id", `String id; "type", `String "function";
    "function", `Assoc ["name", `String name; "arguments", `String (Yojson.Safe.to_string args)]]]]) "tool_calls"
let final_text = "The original norm is saved."
let final_response = response (`Assoc ["role", `String "assistant";
  "content", `String final_text]) "stop"

let target_result = function
  | Agent_core.Types.ToolResult {tool_use_id; _} -> String.equal tool_use_id target_id
  | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolReference _
  | Image _ | Document _ | Audio _ -> false
(* The execution journal records provider blocks. *)
let target_wire_result = function
  | Llm_provider.Types.ToolResult {tool_use_id; _} -> String.equal tool_use_id target_id
  | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolReference _
  | Image _ | Document _ | Audio _ -> false
let target_results (checkpoint : Agent_core.Checkpoint.t) =
  checkpoint.messages |> List.concat_map (fun (m : Agent_core.Types.message) -> m.content)
  |> List.filter target_result
let retained ~session_dir reference =
  Checkpoint.load_retained_exact_snapshot ~session_dir ~reference
  |> require "exact retained checkpoint" |> Checkpoint.exact_snapshot_checkpoint
let native_state binding =
  Registry.direct_native_call ~base_path:binding.Native.base_path
    ~keeper_name:binding.keeper_name ~operation_id:binding.operation_id
  |> require "native authority"

let projection_events projection =
  let through = Projection.current_cursor projection |> require "projection high watermark" in
  let rec read_pages after acc =
    let page = Projection.read_page projection ~after ~through ~limit:256 ()
      |> require "committed projection page" in
    let acc = List.rev_append page.events acc in
    if page.has_more then read_pages page.next_cursor acc else List.rev acc in
  read_pages (Projection.beginning_cursor projection) []

let check_history_redaction (event : Projection.event) =
  let original = Server_dashboard_http_keeper_execution_history.event_json
      ~redact_text:Fun.id ~redact_json:Fun.id event in
  let masked = Server_dashboard_http_keeper_execution_history.event_json
      ~redact_text:(fun _ -> "[REDACTED]") ~redact_json:(fun _ -> `String "[REDACTED]") event in
  let member = Yojson.Safe.Util.member in
  check (of_pp Yojson.Safe.pp) "redaction preserves the canonical event identity"
    (`String (Projection.Event_id.to_string event.event_id)) (member "event_id" masked);
  let payload = member "payload" masked in
  let original_payload = member "payload" original in
  let same_fields label fields before after = List.iter (fun key ->
    check (of_pp Yojson.Safe.pp) (label ^ " " ^ key) (member key before) (member key after)) fields in
  match event.payload with
  | Projection.Node_opened _ ->
    same_fields "node protocol survives masking"
      ["kind"; "ordinal"; "block_kind"; "provider_tool_use_id"; "schedule"; "completion"]
      (member "node" original_payload) (member "node" payload)
  | Node_closed _ ->
    same_fields "terminal protocol survives masking" ["kind"; "failure_kind"]
      (member "terminal" original_payload) (member "terminal" payload)
  | Node_updated {update; _} ->
    (match update with
     | Projection.Output_snapshot _ | Tool_input_snapshot _ | Tool_result _ ->
       let before = member "data" original_payload in
       let after = member "data" payload in
       same_fields "typed content protocol survives masking"
         ["type"; "id"; "tool_use_id"; "is_error"] before after;
       let source_type json = match member "source" json with
         | `Assoc fields -> List.assoc "type" fields
         | `Null -> `Null
         | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> fail "invalid typed media source" in
       check (of_pp Yojson.Safe.pp) "typed media source survives masking"
         (source_type before) (source_type after)
     | Turn_ready _ | Checkpoint_snapshot _ | Provider_event _ | Provider_request_snapshot _
     | Provider_response_snapshot _ | Output_delta _ | Tool_input_delta _ | Tool_progress _ -> ())

let check_original_input ?(runs = 1) (checkpoint : Agent_core.Checkpoint.t) =
  let original = List.filter (fun (message : Agent_core.Types.message) ->
    message.role = Agent_core.Types.User && Agent_core.Types.text_of_content message.content = goal)
      checkpoint.messages in
  check int "original User input occurs once for each run that took it" runs (List.length original);
  List.iter (fun (message : Agent_core.Types.message) ->
    check bool "original speaker metadata survives" true
      (Keeper_input_speaker.classify message.metadata = Keeper_input_speaker.Present speaker)) original

let check_repetition (checkpoint : Agent_core.Checkpoint.t) =
  let frame = Keeper_repetition_context.load checkpoint.context |> require "direct repetition context" in
  let observations = Keeper_repetition_snapshot.observations frame
      ~scope:(Keeper_execution_scope_id.direct_operation operation_id)
    |> require "original direct scope observations" in
  check int "settled article contributes one direct repetition observation" 1
    (List.length (List.filter (fun (observation : Keeper_repetition_snapshot.observation) ->
      String.equal observation.tool_name tool_name) observations))

let effect_counts root =
  let article_rows = List.length (lines (World_constitution_store.ledger_path ~base_path:root)) in
  let rows = Keeper_tool_call_log.read_recent ~keeper_name ~n:32 () |> require "committed tool log" in
  let target_tool_log_rows = List.length (List.filter (fun row ->
    Yojson.Safe.Util.member "tool_use_id" row = `String target_id) rows) in
  article_rows, target_tool_log_rows

let check_effect_counts root =
  let article_rows, target_tool_log_rows = effect_counts root in
  check int "one durable article append, not a repeated write" 1 article_rows;
  check (list (pair string string)) "the original article persists" [keeper_name, article_text]
    (World_constitution_store.load_articles ~base_path:root ~resolve_subject:(fun _ -> true)
     |> require "constitution articles"
     |> List.map (fun (article : World_constitution_types.t) -> article.author, article.text));
  check int "one committed target tool-call row" 1 target_tool_log_rows;
  check int "target approval pre-hook ran once" 1 (count root "approval");
  check int "target post-tool ready callback ran once" 1 (count root "ready")

let check_resume_authority ~env ~root binding =
  let call = match native_state binding with
    | Keeper_native_call.Active call -> call
    | No_native_call | Terminal_unacknowledged _ -> fail "restart lost its Active native receipt" in
  let checkpoint = retained ~session_dir:binding.session_dir call.checkpoint in
  check int "native checkpoint precedes target ToolResult append" 0 (List.length (target_results checkpoint));
  ignore (Keeper_tool_load_receipts.restore ~source:checkpoint.context
    ~target:(Agent_core.Context.create ()) |> require "retained tool-load receipt decodes");
  let loads = Agent_core.Context.get_session checkpoint.context "keeper_tool_loads_within_compaction_epoch" |> Option.get in
  let pending = Yojson.Safe.Util.(loads |> member "pending" |> to_list) in
  check bool "exact checkpoint retains the original target load receipt" true
    (List.exists (fun row -> Yojson.Safe.Util.member "name" row = `String tool_name
      && Yojson.Safe.Util.member "tool_use_id" row = `String load_id) pending);
  let seed = retained ~session_dir:binding.session_dir call.seed_checkpoint in
  check_original_input seed;
  check string "Active call stays on its saved runtime" runtime_id call.runtime_id;
  check string "receipt binds original execution digest" binding.execution_digest call.operation_digest;
  let runtime = Runtime_agent_execution_runtime.get () |> Option.get in
  let dir = Eio.Path.(env#fs / binding.session_dir / "native-executions" / call.call_id) in
  let projection = Agent_core.Agent.open_execution_projection ~runtime ~dir call.locator
    |> require "open Core journal projection" in
  check bool "Core root is still running" true
    (Agent_core.Agent.read_execution_terminal projection |> require "read Core terminal" |> Option.is_none);
  let results = projection_events projection |> List.filter_map (fun (event : Projection.event) ->
    match event.payload with
    | Projection.Node_updated {update=Tool_result result; _} when target_wire_result result -> Some result
    | Node_opened _ | Node_closed _ | Node_updated _ -> None) in
  check int "Core has one committed target ToolResult before checkpoint" 1 (List.length results);
  let before = native_state binding in
  (match Native.load ~binding:{binding with execution_digest=String.make 64 '0'} ~from:(fun () -> 0) with
   | Error _ -> () | Ok _ -> fail "foreign operation digest reused the Active receipt");
  check bool "refused digest does not alter receipt" true
    (Keeper_native_call.equal_state before (native_state binding));
  check_effect_counts root;
  let canonical_result =
    Agent_core.History.of_wire_block (Agent_core.History.Memory_store.create ()) (List.hd results)
    |> Result.get_ok in
  {original_call=call; canonical_result}

(* The restarted turn holds the cut call's history from where an ordinary turn
   reads its own, not whole. *)
let check_reads_history_end ~config ~meta binding =
  let whole = match native_state binding with
    | Keeper_native_call.Active call -> retained ~session_dir:binding.Native.session_dir call.checkpoint
    | No_native_call | Terminal_unacknowledged _ -> fail "restart lost its Active native receipt" in
  match Keeper_turn_resume.load ~config ~meta ~binding with
  | Ok (Keeper_turn_resume.Native_call resumed, _) ->
    let history = Native.history resumed in
    check int "the cut call reads the end of its history" turn_reads_from
      (Keeper_turn_history.first_message history);
    check bool "and holds every message from there on" true
      (List.equal ( = ) (List.drop turn_reads_from whole.Agent_core.Checkpoint.messages)
         (Keeper_turn_history.checkpoint history).messages)
  | Ok ((Admitted_input | Checkpoint _ | Runtime_retry _ | Gate_decision _), _) ->
    fail "the restarted turn does not go on with the cut call"
  | Error (Keeper_turn_resume.Unloadable why) -> fail why
  | Error (Keeper_turn_resume.Handed_to_next_turn _) -> fail "the cut call was handed to the next turn"

(* The call that needs a person. The host makes no such call itself, so the
   model that gets the approval makes it. *)
let reviewed_call root : Keeper_gate.request =
  {keeper_name; operation=Keeper_gate.(scoped_review_operation Person_only);
   effect_kind=Outside_text_laws.Writes_outside; call_summary=None;
   input=`Assoc ["message", `String article_text]; base_path=root; sandbox_profile=None;
   causal_context=None; task_id=None; continuation_channel=None}
let authorize ~answer:_ ~approved:_ = Keeper_gate.Eligible
let approval_path root = Filename.concat root "approval-id"

(* A run that asked for the review ends here: its message is in the history and
   the operation waits. *)
let stop_for_review ~config ~session_dir root =
  let approval_id = match Keeper_gate.decide_review ~authorize (reviewed_call root) with
    | Ok (Keeper_gate.Deferred {approval_id; _}) -> approval_id
    | Ok (Keeper_gate.Allow _ | Keeper_gate.Refused _ | Keeper_gate.Unavailable _) | Error _ -> fail "the call asked for no review" in
  let saved = Checkpoint.load_agent_core_exact_snapshot ~session_dir ~session_id
    |> require "saved history" |> Checkpoint.exact_snapshot_checkpoint in
  let frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
      (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation operation_id))
    |> require "scope of the operation" in
  let context = Agent_core.Context.copy saved.Agent_core.Checkpoint.context ~eio:true in
  Keeper_repetition_scope.save context frame;
  let stopped = {saved with Agent_core.Checkpoint.context; turn_count=saved.turn_count + 1;
    messages=saved.messages @
      [Agent_core.Types.make_message ~metadata:(Keeper_input_speaker.metadata speaker)
         ~role:Agent_core.Types.User [Agent_core.Types.Text goal];
       Agent_core.Types.assistant_msg "This call waits for a person."]} in
  (match Checkpoint.save_agent_core_classified ~session_dir ~history_retained:0
      ~boundary:Agent_core.Checkpoint_objects.Turn_closes stopped with
   | Ok (Checkpoint.Saved _) -> ()
   | Ok (Checkpoint.Stale_noop _) | Error _ -> fail "the history of the stopped run was not saved");
  check bool "the operation waits for the review" true
    (Keeper_direct_gate_continuation.suspend
       ~source:(Ok (Keeper_direct_gate_continuation.Returned_agent_core (Keeper_turn_history.Full stopped)))
       ~config ~keeper_name ~operation_id ~session_dir ~session_id ~approval_ids:[approval_id] ()
     |> require "wait for the review");
  write (approval_path root) approval_id

let approve_review ~config ~meta root =
  let reviewer = Keeper_approval_reviewer.For_testing.dashboard @@ fun ~keeper ->
    check string "the review names the Keeper that asked" keeper_name keeper;
    Some (Authz_types.User_id.of_string "reviewer" |> require "reviewer") in
  Keeper_approval_queue.resolve_as_reviewer ~base_path:root ~id:(read (approval_path root))
      ~decision:Keeper_approval_queue_rules_types.Decision.Approve ~reviewer ()
    |> require "approve the call" |> ignore;
  Keeper_direct_gate_continuation.reconcile ~config ~meta |> require "answer the operation"

let make_reviewed_call root =
  let resolution : Keeper_event_queue.hitl_resolution =
    {approval_id=read (approval_path root); decision=Keeper_event_queue.Hitl_approved;
     channel=Keeper_continuation_channel.keeper ~keeper_name |> require "own channel"} in
  let cycle_grant = Keeper_gate.cycle_grant_of_resolution resolution |> Option.get in
  match Keeper_gate.decide_review ~cycle_grant ~authorize (reviewed_call root) with
  | Ok (Keeper_gate.Allow _) -> ()
  | Ok (Keeper_gate.Deferred _ | Keeper_gate.Refused _ | Keeper_gate.Unavailable _) | Error _ -> fail "the approved call was refused"

(* What a server start does once the Owners are installed and before any Keeper
   turn runs (server_bootstrap_loops.ml): the open tool calls and the open turn
   of the process that stopped get their end. The operation was running, so the
   start leaves open what it had saved. A new process has no accepted range
   either. *)
let end_what_the_stopped_process_left_open config =
  Keeper_model_input_ledger.Table.For_testing.reset ();
  let operation_was_cut_off keeper_name =
    Registry.operation_cut_off_at_start ~base_path:config.Workspace.base_path ~keeper_name
    |> Result.map Option.is_some
    |> Result.map_error Registry.lookup_error_to_string in
  let tails = Keeper_transcript_tail_recovery.recover_open_tails ~operation_was_cut_off config in
  check int "the start reads the saved history" 0 (tails.failed + tails.unparseable);
  let turn_log = Keeper_turn_log_process_start.run ~operation_was_cut_off config in
  check int "the start steps through the Keeper" 1 turn_log.examined;
  check int "and writes the turn's end" 0 turn_log.failed;
  check int "and closes none of its messages" 0 turn_log.closed_open

let run_phase ?(empty_terminal = false) ?(approved = false) ~child ~cut root =
  let fresh = child || empty_terminal in
  let runs_again = not fresh && cut = Returned_turn in
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  Eio_context.set_env env;
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw @@ fun () ->
  Server_startup_state.mark_state_ready ();
  Runtime_agent_execution_runtime.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
    |> require "native execution capability";
  Keeper_tool_call_log.init ~base_path:root ();
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  Prompt_defaults.init ();
  Masc_test_deps.init_unified_tool_registry ();
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  let catalog_snapshot = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () ->
    Runtime_config_commit.For_testing.restore runtime_snapshot;
    Llm_provider.Catalog_snapshot.publish catalog_snapshot);
  let catalog = Printf.sprintf
    "[[models]]\nmodel_id=%S\nprovider_name=\"fixture\"\nbase=\"openai_chat\"\nmax_context_tokens=400000\nmax_output_tokens=256\nsupports_tools=true\nsupports_native_streaming=false\n" model_id in
  Llm_provider.Model_catalog.of_toml_string ~source:"ingress-restart" catalog
    |> require "catalog" |> (fun models -> Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models)));
  let resumed_proof = ref None in
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with (fun index body ->
        record root "provider";
        if fresh then (`OK, match index with
          | 0 -> tool_response load_id "keeper_tool_search" (`Assoc ["names", `List [`String tool_name]])
          | 1 -> tool_response target_id tool_name (`Assoc ["text", `String article_text])
          | _ ->
            if empty_terminal then (
              let messages = Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "messages" |> to_list) in
              let results = List.filter (fun message ->
                Yojson.Safe.Util.member "tool_call_id" message = `String target_id) messages in
              check int "empty terminal follows one transmitted target ToolResult" 1 (List.length results);
              response (`Assoc ["role", `String "assistant"; "content", `Null]) "stop")
            else final_response)
        else (
          let request = Yojson.Safe.from_string body in
          let messages = Yojson.Safe.Util.(request |> member "messages" |> to_list) in
          let results_of id = List.filter (fun message ->
            Yojson.Safe.Util.member "tool_call_id" message = `String id) messages in
          let results = results_of target_id in
          check int "the run after the restart reads exactly one target ToolResult" 1 (List.length results);
          if not runs_again then (
            check int "the tool that finished before it is not asked for again" 1
              (List.length (results_of load_id));
            (* A run that goes on after an approval opens on the outcome of the
               approval. The request came before that, and the compaction anchor
               quotes it. Without an approval the request is a message itself. *)
            let user_contents = List.filter_map (fun message ->
              match Yojson.Safe.Util.member "role" message with
              | `String "user" ->
                Some (Yojson.Safe.to_string (Yojson.Safe.Util.member "content" message))
              | _ -> None) messages in
            let sent_once what text =
              match List.filter (fun content ->
                  Option.is_some (String_util.find_substring content text)) user_contents with
              | [_] -> ()
              | found -> fail (Printf.sprintf "%s is in %d user messages, not one: %s"
                  what (List.length found) (String.concat "\n" user_contents)) in
            sent_once "the request being answered" goal;
            if approved then sent_once "the outcome of its approval" (read (approval_path root));
            let proof = match !resumed_proof with
              | Some proof -> proof
              | None -> fail "provider ran before canonical recovery evidence was checked" in
            let canonical_content = match proof.canonical_result with
              | Agent_core.Types.ToolResult {content; _} -> content
              | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolReference _
              | Image _ | Document _ | Audio _ -> fail "canonical recovery evidence is not a ToolResult" in
            check bool "provider receives the canonically settled result, not a repair placeholder" true
              (Yojson.Safe.Util.member "content" (List.hd results) = `String canonical_content);
            let tools = Yojson.Safe.Util.(request |> member "tools" |> to_list) in
            check bool "loaded target schema survives real tool setup" true
              (List.exists (fun tool -> Yojson.Safe.Util.(tool |> member "function" |> member "name") = `String tool_name) tools));
          `OK, final_response))) in
  let runtime_path = Filename.concat root "runtime.toml" in
  write runtime_path (Printf.sprintf {|[runtime]
default = "main"
[runtime.assignments]
ingress-native-proof = "main"
[providers.fixture]
protocol = "openai-compatible-http"
endpoint = %S
[runtime.orders.main]
steps = [{ service = "fixture", model = %S }]
[runtime.services.fixture.models.%S]
max-context = 400000
tools-support = true
streaming = false
|} server.base_url model_id model_id);
  Runtime.init_default ~config_path:runtime_path |> require "runtime";
  let config = Workspace.default_config root in
  let transition_audit = Filename.concat root "transition-audit.jsonl" in
  Unix.putenv "MASC_KEEPER_TRANSITION_LOG" transition_audit;
  if fresh then (
    ignore (Workspace.init config ~agent_name:(Some "ingress-fixture"));
    (* The admitted turn validates the complete Docker profile even though
       these in-process tools never acquire a guest. The catalog helper only
       records a reference; it neither inspects nor starts Docker. *)
    Masc_test_deps.write_sandbox_image_catalog ~base_path:root
      ["base", "masc-ingress-native-fixture:unused"];
    let keeper_path = Config_dir_resolver.keeper_toml_path_for_base_path
        ~base_path:root keeper_name in
    Fs_compat.mkdir_p (Filename.dirname keeper_path);
    write keeper_path (Otoml.Printer.to_string (Otoml.TomlTable [
      "keeper", Otoml.TomlTable [
        "instructions", Otoml.TomlString (keeper_name ^ " fixture instructions");
        "activation_mode", Otoml.TomlString "manual";
        "sandbox_profile", Otoml.TomlString
          (Keeper_types_profile.sandbox_profile_to_string Keeper_types_profile.Docker);
        "sandbox_image", Otoml.TomlString "base"]]));
    let meta = Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String keeper_name;
      "trace_id", `String session_id; "activation_mode", `String "manual"])
      |> require "meta" in
    Keeper_meta_store.replace_snapshot config meta |> require "persist meta";
    Closed_turns_fixture.save ~keeper_name ~session_dir:(Keeper_fs.keeper_session_dir config session_id)
      ~session_id saved_history saved_turn_ends;
    ignore (Masc_test_deps.write_closed_turn_log ~keepers_dir:(Workspace.keepers_runtime_dir config)
        ~keeper_name ~trace_id:session_id saved_turn_ends : Masc_test_deps.turn_log_closing list);
    match Keeper_turn_start.read ~config ~meta ~base_dir:(Keeper_types_support.session_base_dir_ config)
            ~runtime_id ~model_choice:None with
    | Ok {Keeper_turn_start.saved = Loaded (Keeper_turn_history.Tail _ as history); _} ->
      check int "the turn reads the end of its history" turn_reads_from
        (Keeper_turn_history.first_message history)
    | Ok {Keeper_turn_start.saved = (Loaded (Keeper_turn_history.Full _) | Absent | Superseded); _} ->
      fail "the turn does not read the end of its history"
    | Error error -> fail (Checkpoint.checkpoint_load_error_to_string error));
  let meta = Keeper_meta_store.read_meta config keeper_name |> require "load meta" |> Option.get in
  ignore (Keeper_registry.For_testing.register ~base_path:root keeper_name meta);
  Eio.Switch.on_release sw (fun () -> Keeper_registry.For_testing.unregister ~base_path:root keeper_name);
  if approved then
    Keeper_approval_queue.install_persistence ~base_path:root |> require "approval store" |> ignore;
  let session_dir = Keeper_fs.keeper_session_dir config session_id in
  Masc_test_deps.with_publication_recovery_registry ~sw ~fs:env#fs ~registry_root:root
  @@ fun publication_registry ->
  let publication_recovery_provider = Masc_test_deps.publication_recovery_provider publication_registry in
  let settled = Eio.Stream.create 1 in
  let execute ~sw:turn_sw ~keeper_name:_ ~claim =
    record root "ingress";
    let operation : Keeper_chat_operation.t = claim () |> require "claim" |> Option.get in
    check bool "Owner claims the original input" true (operation.input = Some (original_input ()));
    check bool "Owner preserves original source" true
      (operation.source = canonical_source);
    check bool "Owner preserves original ID" true
      (Keeper_chat_operation.Operation_id.equal operation_id operation.operation_id);
    let digest_path = Filename.concat root "original-execution-digest" in
    if fresh then write digest_path operation.execution_digest
    else check string "execution digest is unchanged after restart" (read digest_path) operation.execution_digest;
    let binding : Native.binding = {base_path=root;keeper_name;operation_id;
      execution_digest=operation.execution_digest;session_dir;session_id} in
    if runs_again then
      check bool "the call of the run that ended is not the next run's" true
        (Keeper_native_call.equal_state Keeper_native_call.No_native_call (native_state binding))
    else if not fresh then (
      check_reads_history_end ~config ~meta binding;
      resumed_proof := Some (check_resume_authority ~env ~root binding));
    (* The stream route asks the same questions before it dispatches the
       claimed run. This fixture writes no event journal, and the process that
       died would have left events in it. *)
    let run =
      Server_keeper_operation_transcript.run_of_claim
        ~first_seq:(if fresh then 0 else 1)
        ~runs:(fun () -> Ok [])
        ~trail:(fun () -> Ok (Keeper_chat_tool_trail.create ()))
        ~pending:
          (Keeper_direct_gate_continuation.pending ~base_path:root ~keeper_name ~operation_id
           |> require "pending continuation")
        ~native_call:(native_state binding)
      |> require "the run of the claim" in
    check bool "the claim says how the run before it ended" true
      (match run with
       | Server_keeper_operation_transcript.First_run
       | Later_run {earlier=Stored_wait; _} -> fresh
       | Later_run {earlier=Open_call _; _} -> not fresh && not runs_again
       | Later_run {earlier=Cut_off; _} -> runs_again);
    if approved && child && not (Sys.file_exists (approval_path root)) then (
      stop_for_review ~config ~session_dir root;
      Keeper_operation_runner.Operation_deferred)
    else
    let gate = Keeper_tool_approval_gate.create ~occurrence_for:(Fun.const None) ~origin:Keeper_tool_approval_gate.Non_slack
        ~registry:(Keeper_tool_approval_registry.create ())
        ~late_approvals:(Keeper_late_approval.create ()) ~publish:(fun _ -> ())
        ~redact_text:Fun.id ~clock:env#clock ~base_path:root ~keeper_name
        ~timeout_sec:(fun () -> Some Exact_output_fixture.fixture_wait_seconds) in
    let approval_gate = {gate with Keeper_tool_approval_gate.pre_tool_use=(fun ~identity_tool_index event ->
      (match event with
       | Agent_core.Hooks.PreToolUse {tool_name=name; _} when String.equal name tool_name -> record root "approval"
       | PreToolUse _ | BeforeTurn _ | BeforeTurnParams _ | AfterTurn _ | AfterRestoredTurn _ | PostToolUse _
       | PostToolUseFailure _ | OnToolError _ | OnError _ | OnStop _ -> ());
      gate.pre_tool_use ~identity_tool_index event)} in
    check bool "the real approval policy remains Auto" true
      (Keeper_tool_approval_mode.resolve (Keeper_tool_approval_mode.shared ()) ~keeper_name
       = Keeper_tool_approval_mode.Auto);
    let on_tool_result_ready ~tool_call_id ~turn:_ ~planned_index:_ ~execution_id:_ ~is_error:_ =
      if String.equal tool_call_id target_id then (
        record root "ready";
        if approved then make_reviewed_call root;
        if child && cut = Settled_result then Unix._exit (exit_code cut)) in
    let ctx : _ Keeper_types_profile.context = {config;agent_name="original-owner";sw=turn_sw;
      clock=env#clock;proc_mgr=Some env#process_mgr;net=Some env#net;publication_recovery_provider} in
    let message = Keeper_invocation_contract.direct_message ~media_store:(Agent_core.History.Memory_store.create ()) ~keeper_name ~prompt:goal ~direct_reply:false
        ~turn_instructions:"Preserve this original task." ~channel:"fixture" ~user_blocks:[] ~attachments:[] ()
      |> require "direct message" in
    (* The resumed conversation is older than its writer record. *)
    let writer_record =
      Keeper_session_record.place ~base_path:config.base_path ~keeper_name
    in
    if not fresh then Sys.remove (Keeper_session_record.path writer_record);
    let dispatched = Keeper_turn_dispatch_authority.run (fun admission_token ->
      Keeper_turn.handle_keeper_msg_admitted ~operation_id ~admission_token ~input_speaker:speaker
        ~chat_writer:Slack_turn_admission_laws.Not_slack
        ~input_writers:[]
        ~input_marker:
          (match Keeper_input_marker.load_or_create ~dir:(Workspace.masc_dir config) with
           | Ok key -> Keeper_input_marker.of_operation key operation_id
           | Error error -> fail (Keeper_input_marker.error_to_string error))
        ~approval_gate ~on_tool_result_ready ctx message) in
    (match dispatched with
     | Keeper_request_outcome.Turn_failed {failure; _} -> fail (Keeper_request_failure.summary failure)
     | Keeper_request_outcome.Turn_answered answer ->
       check bool "this turn answers the request" false
         (Keeper_turn_outcome.answer_comes_later answer.turn_outcome);
       if approved then (
         check string "the answer of the approved run is kept" final_text answer.text;
         check bool "the operation owes no approval any more" true
           ((Registry.direct_gate_obligations ~base_path:root ~keeper_name ~operation_id
             |> require "owed approvals") = []);
         check bool "the decision is received, so no turn takes it" true
           (Keeper_approval_queue.continuation_settled_chat_projection_present ~base_path:root ~keeper_name
              ~approval_id:(read (approval_path root)))));
    (* The person's own words are stored as theirs. The request sent again with
       the approval's outcome is the host's text and names them. *)
    if not empty_terminal then (
      let stored = Keeper_canonical_turn_store.list_turns ~keeper_id:keeper_name
          ~keepers_dir:(Config_dir_resolver.keepers_dir_for_base_path ~base_path:root)
        |> require "stored turns" in
      match List.rev stored with
      | {Keeper_canonical_turn_store.user_input; input_speaker; _} :: _ ->
        check bool "the approval's outcome is stored with the request" approved
          (not (String.equal user_input goal));
        check bool "the stored message says who wrote it" true
          (Option.equal Keeper_input_speaker.equal input_speaker
            (Some (if approved
              then Keeper_input_speaker.(sent_again ~requested_by:Owner ~request:goal)
              else speaker)))
      | [] -> fail "the turn left no stored message");
    check bool "a turn without a writer record starts one midway" true
      (match Keeper_session_record.read_lines writer_record with
       | Ok ((_, Ok Keeper_session_record.Started_midway) :: _) -> true
       | Ok _ | Error _ -> false);
    (match
       lines transition_audit
       |> List.filter_map (fun line ->
         match Yojson.Safe.Util.member "completed_turn" (Yojson.Safe.from_string line) with
         | `Null -> None
         | turn -> Some turn)
       |> List.rev
     with
     | turn :: _ ->
       check string "accepted direct turn is substantive in the audit" "substantive"
         Yojson.Safe.Util.(turn |> member "outcome" |> to_string);
       check string "direct turn retains its chat cause" "chat_request"
         Yojson.Safe.Util.(turn |> member "wake" |> member "kind" |> to_string)
     | [] -> fail "expected a completed audit turn");
    let terminal_call = match native_state binding with
      | Keeper_native_call.Terminal_unacknowledged (call, {Agent_core.Agent.outcome; recovery=Retire}) ->
        (* Core still rejects an empty terminal. Keeper's saved-tool proof
           accepts that known failed/retirable result as message completion;
           it must not rewrite the SDK's actual terminal observation. *)
        check bool "native disposition honestly records the SDK outcome" true
          (match empty_terminal, outcome with
           | true, Agent_core.Agent.Terminal_failed
           | false, Agent_core.Agent.Terminal_succeeded -> true
           | (true | false), (Terminal_succeeded | Terminal_failed | Terminal_cancelled) -> false);
        call
      | No_native_call | Active _ | Terminal_unacknowledged _ -> fail "real ingress omitted its retirable native terminal receipt" in
    let checkpoint = retained ~session_dir terminal_call.checkpoint in
    check (list string) "the call's checkpoint holds the messages the turn did not read"
      (texts saved_history) (texts (List.take (List.length saved_history) checkpoint.messages));
    check_original_input ~runs:(if runs_again then 2 else 1) checkpoint;
    check int "final checkpoint includes target result once" 1 (List.length (target_results checkpoint));
    (match !resumed_proof with
     | None -> ()
     | Some proof ->
       check string "resume finishes the original native call" proof.original_call.call_id terminal_call.call_id;
       check bool "resume retains the original Core execution locator" true
         (Yojson.Safe.equal
           (Agent_core.Agent.execution_locator_to_yojson proof.original_call.locator)
           (Agent_core.Agent.execution_locator_to_yojson terminal_call.locator));
       check bool "final retained result exactly equals canonical journal evidence" true
         (target_results checkpoint = [proof.canonical_result]));
    check_repetition checkpoint;
    check_effect_counts root;
    if empty_terminal then (
      let runtime = Runtime_agent_execution_runtime.get () |> Option.get in
      let dir = Eio.Path.(env#fs / session_dir / "native-executions" / terminal_call.call_id) in
      let projection = Agent_core.Agent.open_execution_projection ~runtime ~dir terminal_call.locator
        |> require "open completed call before Owner settlement" in
      let events = projection_events projection in
      List.iter check_history_redaction events;
      let events = List.map
          (Server_dashboard_http_keeper_execution_history.event_json ~redact_text:Fun.id ~redact_json:Fun.id) events in
      write (Filename.concat root "history-before-settlement.json") (Yojson.Safe.to_string (`List events)));
    if child then Unix._exit (exit_code cut);
    Keeper_operation_runner.Operation_succeeded {outcome_ref="real-ingress-native-recovered"}
  in
  let runner : Keeper_operation_runner.operation_runner = {ready=(fun ~keeper_name:_ -> true);execute;
    on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution ->
      Eio.Stream.add settled execution); on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ()); on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())} in
  Registry.install_from_store ~sw ~operation_runner:(Some runner) config
    |> require "install real Owner" |> ignore;
  if not fresh then end_what_the_stopped_process_left_open config;
  Keeper_direct_native_continuation.complete_restart_settlements
    ~runtime:(Runtime_agent_execution_runtime.get () |> Option.get) ~base_path:root
    |> require "complete startup native journal settlement" |> ignore;
  if fresh then Registry.submit_operation ~base_path:root ~keeper_name ~operation_id ~source ~input:(original_input ())
    |> require "submit original operation" |> ignore;
  let next_settled () = Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds
      (fun () -> Eio.Stream.take settled) in
  if approved && child then (
    (match next_settled () with
     | Keeper_operation_runner.Operation_deferred -> ()
     | Operation_succeeded _ | Operation_handed_over _ -> fail "the operation did not stop for its review"
     | Operation_failed {detail;_} -> fail detail);
    approve_review ~config ~meta root);
  (match next_settled () with
   | Keeper_operation_runner.Operation_succeeded _ -> ()
   | Operation_failed {detail;_} -> fail detail
   | Operation_handed_over _ | Operation_deferred -> fail "fixture unexpectedly deferred");
  let operation = Registry.exact_operation ~base_path:root ~keeper_name operation_id |> require "final operation" |> Option.get in
  check bool "Owner committed the exact terminal receipt" true
    (match operation.state with
     | Keeper_chat_operation.Succeeded {outcome_ref;_} -> outcome_ref = "real-ingress-native-recovered"
     | Queued | Running _ | Failed _ | Cancelled _ -> false);
  check bool "Owner atomically acknowledged native authority" true
    (Registry.direct_native_call ~base_path:root ~keeper_name ~operation_id |> require "final native state"
     |> Keeper_native_call.equal_state Keeper_native_call.No_native_call);
  if empty_terminal then (
    let duplicate = Registry.submit_operation ~base_path:root ~keeper_name ~operation_id
        ~source ~input:(original_input ()) |> require "duplicate completed message" in
    check bool "duplicate admission recognizes the completed original" true duplicate.existing;
    check int "duplicate admission does not queue another turn" 0 duplicate.queued_count;
    check bool "duplicate retains terminal success" true
      (match duplicate.operation.state with
       | Keeper_chat_operation.Succeeded _ -> true
       | Queued | Running _ | Failed _ | Cancelled _ -> false);
    Eio.Fiber.yield ();
    check int "duplicate does not reenter the admitted message" 1 (count root "ingress");
    check int "duplicate does not call the provider again" 3 (count root "provider"));
  check_effect_counts root;
  effect_counts root

let test_restart ?(approved = false) cut () =
  let root = Filename.temp_dir "keeper-ingress-restart-" "" in
  let executable_before = executable_sha256 () in
  Fun.protect ~finally:(fun () ->
    Eio_main.run (fun env -> Eio.Path.rmtree ~missing_ok:true Eio.Path.(env#fs / root))) (fun () ->
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      let child = if approved then "--ingress-approved-child" else "--ingress-native-child" in
      let process = Eio.Process.spawn ~sw env#process_mgr
          [Sys.executable_name; child; cut_name cut; root] in
      match Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds
          (fun () -> Eio.Process.await process) with
      | `Exited code -> check int "hard process cut at the requested boundary" (exit_code cut) code
      | `Signaled signal -> failf "child died from signal %d" signal));
    let article_rows, target_tool_log_rows = run_phase ~approved ~child:false ~cut root in
    (* A run asks for the tool, calls it and answers. The run that starts from
       the message again finds the result and answers. *)
    check int "provider requests of every run" (match cut with Settled_result -> 3 | Returned_turn -> 4)
      (count root "provider");
    let executable_after = executable_sha256 () in
    check string "the child and parent used an unchanged executable" executable_before executable_after;
    let case = if approved then "approved" else cut_name cut in
    emit_evidence ~root ~case ~executable_sha256:executable_after ~article_rows ~target_tool_log_rows)

let read_completed_history_in_new_process root =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs env#fs;
  Runtime_agent_execution_runtime.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
    |> require "initialize observation runtime";
  let page = Keeper_native_execution_history.list_calls ~base_path:root ~keeper_name ~operation_id
      ~after_call_id:None ~limit:1 |> require "list completed calls without an Owner" in
  let call = match page.calls with
    | [call] -> call | _ -> fail "completed message has no exact native call" in
  let rec read_pages after through acc =
    let result = Keeper_native_execution_history.read_page ~base_path:root ~keeper_name ~operation_id
        ~call_id:call.call_id ~after ~through ~limit:2 |> require "read completed Core page" in
    let page = result.page in
    let events = List.map (Server_dashboard_http_keeper_execution_history.event_json ~redact_text:Fun.id ~redact_json:Fun.id) page.events in
    let acc = List.rev_append events acc in
    if page.has_more then read_pages (Some page.next_cursor) (Some page.high_watermark) acc
    else List.rev acc in
  let events = read_pages None None [] in
  let expected = read (Filename.concat root "history-before-settlement.json") |> Yojson.Safe.from_string in
  check bool "new process reads identical occurrence, parent, topology and content observations" true
    (Yojson.Safe.equal expected (`List events))

let test_empty_terminal_completes_message_without_replay () =
  let root = Filename.temp_dir "keeper-ingress-empty-terminal-" "" in
  Fun.protect ~finally:(fun () ->
    Eio_main.run (fun env -> Eio.Path.rmtree ~missing_ok:true Eio.Path.(env#fs / root))) (fun () ->
    let article_rows, target_tool_log_rows =
      run_phase ~empty_terminal:true ~child:false ~cut:Settled_result root in
    check int "loader, target tool, then empty terminal" 3 (count root "provider");
    check int "one admitted message execution" 1 (count root "ingress");
    check int "one durable tool effect" 1 article_rows;
    check int "one durable target tool log row" 1 target_tool_log_rows;
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      let process = Eio.Process.spawn ~sw env#process_mgr
          [Sys.executable_name; "--read-completed-native-history"; root] in
      match Eio.Process.await process with
      | `Exited 0 -> ()
      | `Exited code -> failf "completed history observer exited %d" code
      | `Signaled signal -> failf "completed history observer died from signal %d" signal));
    check int "history observation did not call the provider" 3 (count root "provider");
    check int "history observation did not install an executor" 1 (count root "ingress");
    check_effect_counts root;
    let config = Workspace.default_config root in
    let path = Keeper_chat_operation_store.path_for_keeper
        ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config) ~keeper_name in
    let store = Keeper_chat_operation_store.open_existing ~path
      |> require "reopen settled operation store" in
    Fun.protect ~finally:(fun () ->
      Keeper_chat_operation_store.close store |> require "close reopened operation store") (fun () ->
      let operation = Keeper_chat_operation_store.get store operation_id
        |> require "read persisted empty-terminal operation" |> Option.get in
      check bool "empty terminal durably completed the exact original message" true
        (match operation.state with
         | Keeper_chat_operation.Succeeded {outcome_ref; _} -> outcome_ref = "real-ingress-native-recovered"
         | Queued | Running _ | Failed _ | Cancelled _ -> false);
      check bool "original caller identity survives settlement" true
        (operation.source = canonical_source)))

let () = match Array.to_list Sys.argv with
  | [_; "--read-completed-native-history"; root] -> read_completed_history_in_new_process root
  | [_; "--ingress-native-child"; "settled"; root] -> ignore (run_phase ~child:true ~cut:Settled_result root)
  | [_; "--ingress-native-child"; "terminal"; root] -> ignore (run_phase ~child:true ~cut:Returned_turn root)
  | [_; "--ingress-approved-child"; "settled"; root] ->
    ignore (run_phase ~approved:true ~child:true ~cut:Settled_result root)
  | _ -> run "Keeper direct ingress native restart" ["real ingress", [
      test_case "settled result resumes through the original Keeper turn" `Quick (test_restart Settled_result);
      test_case "an approved call made before the stop keeps its answer" `Quick
        (test_restart ~approved:true Settled_result);
      test_case "a run whose answer the Owner never got runs again without repeating its tool" `Quick
        (test_restart Returned_turn);
      test_case "empty terminal completes the original message without tool replay" `Quick
        test_empty_terminal_completes_message_without_replay]]
