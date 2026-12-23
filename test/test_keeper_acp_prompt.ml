open Alcotest
open Masc
module Runtime_acp_protocol = Runtime_acp_protocol
module Runtime_acp_error = Runtime_acp_error
module Runtime_acp_client = Runtime_acp_client
module Host = Keeper_official_client_host
module Outbox = Keeper_client_tool_outbox
module Prompt = Keeper_acp_prompt

let keeper_name = "acp-receipts"
let limit = Runtime_acp_protocol.antigravity_message_max_bytes
let ok = function Ok value -> value | Error detail -> fail detail

let prepared : Host.prepared_turn =
  { messages = []
  ; system_prompt = "Keep the caller's results."
  ; start_context = "Current observations"
  ; composed_context = None
  ; turn_observation = None
  ; tools = []
  ; reasoning_effort = None
  }
;;

let with_receipt bytes check_run =
  Eio_main.run @@ fun _ ->
  Eio.Switch.run @@ fun sw ->
  let base_path = Filename.temp_dir "acp-results-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let origin = Keeper_continuation_channel.unrouted "ACP test" in
  ok
    (Outbox.retain ~base_path ~keeper_name ~origin
       { thread_id = "thread"
       ; turn_id = "turn"
       ; call_id = "previous-call"
       ; tool_name = "Read"
       ; arguments = Outbox.Known (`Assoc [])
       ; response = `String (String.make bytes 'r')
       });
  let run =
    Outbox.run_carrier ~base_path ~keeper_name ~artifact_reader_available:true
      ~viewer:Unowned_only ~read_media:None
  in
  let snapshot, carrier = ok (Outbox.run_carrier_load run) in
  check_run ~base_path carrier;
  let pending = ok (Outbox.load ~base_path ~keeper_name ~viewer:Unowned_only) in
  check (list string) "composition did not consume a receipt"
    (Outbox.receipt_ids snapshot) (Outbox.receipt_ids pending)
;;

let start ?(driver = Runtime_acp_protocol.Antigravity) ?(use_meta_append = true)
    ?(project_within = fun ~history_budget:_ -> fail "unexpected history cut")
    carrier ~goal turn =
  match Prompt.start ~keeper_name ~driver ~carrier ~use_meta_append ~started_at:0.
          ~goal ~project_within turn with
  | Ok start -> start
  | Error (Keeper_acp_start_fit.Over _) -> fail "host would cut this message"
  | Error (Keeper_acp_start_fit.Failed _) -> fail "start projection failed"
;;

let check_address ~base_path ~inline ~prompt carrier =
  check bool "results sent by address" true (Outbox.carrier_form carrier = By_address);
  let sha256 = Agent_core_sha256.hex inline in
  let first = String_util.find_substring prompt sha256 in
  check bool "one copy of the address on the wire" true
    (Option.is_some first && first = String_util.rfind_substring prompt sha256);
  let store = Tool_blob_store.create ~base_path in
  match Tool_blob_store.fetch store ~sha256 with
  | Ok (Some body) -> check string "all inline bytes recoverable" inline body
  | Ok None -> fail "missing result blob"
  | Error error -> fail (Tool_blob_store.fetch_error_to_string error)
;;

let test_start () =
  List.iter
    (fun use_meta_append ->
       with_receipt limit @@ fun ~base_path carrier ->
       let inline = String.concat "\n\n" (Outbox.carrier_context carrier) in
       let history = [ Agent_core.Types.user_msg "retain this history" ] in
       let turn = { prepared with messages = history } in
       let sent = start ~use_meta_append carrier ~goal:"continue" turn in
       check_address ~base_path ~inline ~prompt:sent.prompt carrier;
       check bool "whole history and the selected results" true
         (sent.messages = history @ Option.to_list (Outbox.carrier_message carrier));
       check bool "opening is within the host limit" true (String.length sent.prompt <= limit);
       check (option string) "separate system channel"
         (if use_meta_append then Some turn.system_prompt else None) sent.system_prompt_append)
    [ true; false ]
;;

let test_new_run_can_deliver_text () =
  with_receipt 4096 @@ fun ~base_path _ ->
  let fresh () =
    let run =
      Outbox.run_carrier ~base_path ~keeper_name ~artifact_reader_available:false
        ~viewer:Unowned_only ~read_media:None
    in
    snd (ok (Outbox.run_carrier_load run))
  in
  let resume carrier held system_notice =
    Prompt.resume ~keeper_name ~driver:Antigravity ~carrier ~held ~system_notice
      ~goal:"continue" prepared
  in
  let first = fresh () in
  let original = resume first [] None in
  let notice = String.make (limit - String.length original.prompt) 'n' in
  let sent = resume first [] (Some notice) in
  check bool "the notice required an address" true (Outbox.carrier_form first = By_address);
  (* An address in the session does not prove that the model could read
     its contents. Offline maintenance may also remove the temporary blob. *)
  let store = Tool_blob_store.create ~base_path in
  Fs_compat.remove_tree (Tool_blob_store.root_dir store);
  let next = resume (fresh ()) sent.held_context None in
  check string "deliver the fitting original" original.prompt next.prompt;
  check bool "the session now holds the text" true (next.held_context = original.held_context)
;;

let test_boundaries () =
  with_receipt 4096 @@ fun ~base_path:_ carrier ->
  let first = start carrier ~goal:"x" prepared in
  let goal = String.make (limit - String.length first.prompt + 1) 'g' in
  let sent = start carrier ~goal prepared in
  check int "exact limit fits" limit (String.length sent.prompt);
  check bool "at the limit stays inline" true (Outbox.carrier_form carrier = Inline);
  let over = goal ^ "x" in
  ignore (start ~driver:Kimi_code ~use_meta_append:false carrier ~goal:over prepared);
  check bool "unmeasured host stays inline" true (Outbox.carrier_form carrier = Inline);
  let sent = start carrier ~goal:over prepared in
  check bool "one byte over switches" true (Outbox.carrier_form carrier = By_address);
  check bool "the shorter form fits" true (String.length sent.prompt <= limit)
;;

let test_resume () =
  with_receipt 4096 @@ fun ~base_path carrier ->
  let inline = String.concat "\n\n" (Outbox.carrier_context carrier) in
  let resume held system_notice =
    Prompt.resume ~keeper_name ~driver:Antigravity ~carrier ~held ~system_notice
      ~goal:"continue" prepared
  in
  let original = resume [] None in
  let held = original.held_context in
  let too_long = Some (String.make limit 's') in
  let unchanged = resume held too_long in
  check bool "unrelated overrun leaves held receipts alone" true
    (unchanged.held_context = held && Outbox.carrier_form carrier = Inline);
  let notice = Some (String.make (limit - String.length original.prompt) 's') in
  let sent = resume [] notice in
  check_address ~base_path ~inline ~prompt:sent.prompt carrier;
  check bool "notice plus new delta fits" true (String.length sent.prompt <= limit);
  let messages = Option.to_list (Outbox.carrier_message carrier) in
  let addressed = Host.start_held_context ~turn_observation:None messages in
  check bool "settlement records the delivered form" true
    (sent.held_context = addressed && addressed <> held);
  let next = resume sent.held_context None in
  let empty = Host.resume_prompt ~goal:"continue" ~held:[] ~turn_observation:None [] in
  check string "same form omits unchanged results" empty.prompt next.prompt
;;

let test_new_run_still_over () =
  with_receipt limit @@ fun ~base_path carrier ->
  let goal = "continue" in
  let start = start carrier ~goal prepared in
  let held = Host.start_held_context ~turn_observation:None start.messages in
  (* The new run must validate the address before omitting it. Offline
     maintenance may have removed the temporary blob between runs. *)
  let store = Tool_blob_store.create ~base_path in
  Fs_compat.remove_tree (Tool_blob_store.root_dir store);
  let run =
    Outbox.run_carrier ~base_path ~keeper_name ~artifact_reader_available:true
      ~viewer:Unowned_only ~read_media:None
  in
  let _, carrier = ok (Outbox.run_carrier_load run) in
  let inline = String.concat "\n\n" (Outbox.carrier_context carrier) in
  let next =
    Prompt.resume ~keeper_name ~driver:Antigravity ~carrier ~held
      ~system_notice:None ~goal prepared
  in
  let empty = Host.resume_prompt ~goal ~held:[] ~turn_observation:None [] in
  check string "new run omits the already delivered address" empty.prompt next.prompt;
  check bool "the pending receipt has the same digest" true (held = next.held_context);
  let sha256 = Agent_core_sha256.hex inline in
  check bool "the previously held blob is readable again" true
    (Tool_blob_store.fetch store ~sha256 = Ok (Some inline))
;;

let test_resume_fallback () =
  with_receipt 4096 @@ fun ~base_path _ ->
  let results =
    Prompt.results_for_run ~base_path ~keeper_name ~viewer:Unowned_only ~read_media:None
  in
  let attempt = ok (results prepared) in
  let resume system_notice =
    Prompt.resume ~keeper_name ~driver:Antigravity ~carrier:attempt.resume_carrier
      ~held:[] ~system_notice ~goal:"continue" prepared
  in
  let delta = resume None in
  let notice = String.make (limit - String.length delta.prompt) 's' in
  ignore (resume (Some notice));
  check bool "only the planned resume needed an address" true
    (Outbox.carrier_form attempt.resume_carrier = By_address);
  let fresh = start attempt.start_carrier ~goal:"continue" prepared in
  let message = Outbox.context_message ~read_media:None attempt.snapshot in
  check bool "fresh start still carries the original bytes" true
    (fresh.messages = Option.to_list message);
  attempt.record_delivery (Host.Whole_input_transmitted fresh.messages);
  check bool "the discarded resume cannot affect a retry" true
    (Outbox.carrier_form (ok (results prepared)).start_carrier = Inline)
;;

let test_reader_follows_hook () =
  with_receipt limit @@ fun ~base_path _ ->
  let schema = Keeper_runtime_schemas_toml.artifact_read in
  let tool =
    let wire =
      Agent_core.Types.tool_schema_of_input_schema ~name:schema.name
        ~description:schema.description ~input_schema:schema.input_schema ()
      |> Result.get_ok
    in
    Agent_core.Tool.of_schema
      ~descriptor:(Agent_core.Tool.ordinary_descriptor Agent_core.Tool_contract.Concurrent)
      wire (fun _ _ -> fail "composition must not call the tool")
  in
  let results =
    Prompt.results_for_run ~base_path ~keeper_name ~viewer:Unowned_only ~read_media:None
  in
  let enabled = { prepared with tools = [ tool ] } in
  let first = ok (results enabled) in
  let sent = start first.start_carrier ~goal:"continue" enabled in
  first.record_delivery (Host.Whole_input_transmitted sent.messages);
  let retry = ok (results enabled) in
  check bool "same surface retains a dispatched address" true
    (Outbox.carrier_form retry.start_carrier = By_address);
  let disable _ =
    Agent_core.Hooks.AdjustParams
      { Agent_core.Hooks.default_turn_params with tool_choice = Some None_ }
  in
  let hooks = { Agent_core.Hooks.empty with before_turn_params = Some disable } in
  let disabled =
    Host.prepare_turn ~runtime_label:"Antigravity" ~keeper_name ~turn_count:1
      ~system_prompt:prepared.system_prompt ~tools:[ tool ] ~initial_messages:[]
      ~model_input_projection:None ~hooks:(Some hooks) ~composed_context:None
      ~configured_reasoning_effort:None
    |> Result.get_ok
  in
  let last = ok (results disabled) in
  (* The retry reserves results before fitting the opening message. Once
     delivered by address, the original inline data would not even pass
     that range projection. *)
  let admits carrier =
    let reserved_bytes =
      String.length disabled.system_prompt + String.length "continue"
      + Option.fold ~none:0 ~some:Host.measure_message_bytes (Outbox.carrier_message carrier)
    in
    Runtime_model_input_tail_window.project ~allow_empty_history:true
      ~measure_message_bytes:Host.measure_message_bytes ~capacity_bytes:limit
      ~reserved_bytes []
    |> Result.is_ok
  in
  check bool "retry can project history before rendering" true (admits last.start_carrier);
  ignore (start last.start_carrier ~goal:"continue" disabled);
  let without_reader =
    Outbox.carrier ~base_path ~artifact_reader_available:false first.snapshot
  in
  check bool "an inline reservation would refuse the retry" false (admits without_reader);
  ignore (ok (Outbox.switch_to_address without_reader));
  check (list string) "no inaccessible reader in the selected carrier"
    (Outbox.carrier_context without_reader) (Outbox.carrier_context last.start_carrier);
  check bool "the earlier reader instruction was different" true
    (Outbox.carrier_context first.start_carrier <> Outbox.carrier_context last.start_carrier)
;;

let test_failed_write () =
  with_receipt limit @@ fun ~base_path carrier ->
  let original = Outbox.carrier_context carrier in
  let store = Tool_blob_store.create ~base_path in
  Out_channel.with_open_bin (Tool_blob_store.root_dir store) (fun _ -> ());
  let project_within ~history_budget:_ = Ok [] in
  match Prompt.start ~keeper_name ~driver:Antigravity ~carrier ~use_meta_append:true
          ~started_at:0. ~goal:"continue" ~project_within prepared with
  | Error (Keeper_acp_start_fit.Over _) ->
    check bool "no dangling address" true (Outbox.carrier_form carrier = Inline);
    check (list string) "retained bytes unchanged" original (Outbox.carrier_context carrier)
  | Ok _ | Error (Keeper_acp_start_fit.Failed _) -> fail "expected the original size refusal"
;;

let test_defer_before_history_cut () =
  with_receipt 4096 @@ fun ~base_path:_ carrier ->
  let history = [ Agent_core.Types.user_msg (String.make limit 'x') ] in
  let turn = {prepared with messages=history} in
  let reductions = ref 0 in
  let reduce_previous () = incr reductions; true in
  match Prompt.start ~keeper_name ~driver:Antigravity ~carrier ~use_meta_append:true
          ~started_at:0. ~goal:"continue" ~reduce_previous
          ~project_within:(fun ~history_budget:_ -> fail "history was cut before prior") turn with
  | Error (Keeper_acp_start_fit.Over _) -> check int "one request to reassemble" 1 !reductions
  | Ok _ | Error (Keeper_acp_start_fit.Failed _) -> fail "expected a measured local overrun"
;;

let test_cuts_and_floor () =
  with_receipt limit @@ fun ~base_path:_ carrier ->
  let long = String.make limit 'l' in
  let turn = { prepared with messages = [ Agent_core.Types.user_msg long ] } in
  let project_within ~history_budget:_ =
    check bool "switch precedes any history cut" true (Outbox.carrier_form carrier = By_address);
    Ok []
  in
  let sent = start ~project_within carrier ~goal:"continue" turn in
  check bool "only history was cut" true
    (sent.messages = Option.to_list (Outbox.carrier_message carrier));
  match Prompt.start ~keeper_name ~driver:Antigravity ~carrier ~use_meta_append:true
          ~started_at:0. ~goal:long ~project_within prepared with
  | Error (Keeper_acp_start_fit.Over over) ->
    check int "host limit preserved" limit over.max_bytes;
    check bool "the non-droppable parts still exceed it" true (over.message_bytes > limit)
  | Ok _ | Error (Keeper_acp_start_fit.Failed _) -> fail "expected a typed refusal"
;;

let test_ndjson_line_ceiling () =
  Eio_main.run @@ fun _ ->
  check int "NDJSON stdout ceiling raised to 64 MiB" (64 * 1024 * 1024)
    Runtime_acp_client.For_testing.max_ndjson_line_bytes;
  let fitting =
    Eio.Buf_read.of_flow ~max_size:64 (Eio.Flow.string_source "{\"jsonrpc\":\"2.0\"}\n")
  in
  (match Runtime_acp_client.For_testing.read_ndjson_line ~max_bytes:64 fitting with
   | Runtime_acp_client.For_testing.Ndjson_line line ->
     check string "fitting NDJSON line decoded" "{\"jsonrpc\":\"2.0\"}" line
   | Runtime_acp_client.For_testing.Ndjson_eof | Runtime_acp_client.For_testing.Ndjson_line_too_long _ ->
     fail "expected fitting NDJSON line");
  (match Runtime_acp_client.For_testing.read_ndjson_line ~max_bytes:64 fitting with
   | Runtime_acp_client.For_testing.Ndjson_eof -> ()
   | Runtime_acp_client.For_testing.Ndjson_line _ | Runtime_acp_client.For_testing.Ndjson_line_too_long _ ->
     fail "expected EOF after fitting NDJSON line");
  let oversized =
    Eio.Buf_read.of_flow ~max_size:64
      (Eio.Flow.string_source (String.make 65 'x' ^ "\n"))
  in
  (match Runtime_acp_client.For_testing.read_ndjson_line ~max_bytes:64 oversized with
   | Runtime_acp_client.For_testing.Ndjson_line_too_long { max_bytes } ->
     check int "reported ceiling matches reader limit" 64 max_bytes
   | Runtime_acp_client.For_testing.Ndjson_line _ | Runtime_acp_client.For_testing.Ndjson_eof ->
     fail "expected Ndjson_line_too_long for oversized frame");
  check string "oversized frame detail"
    "stdout NDJSON frame exceeded 64-byte ceiling"
    (Runtime_acp_client.For_testing.ndjson_line_too_long_detail ~max_bytes:64)
;;

let test_muse_input_too_large_rpc_error () =
  let data =
    Some (`Assoc [ "kind", `String "inputTooLarge"; "limitBytes", `Int 10485760 ])
  in
  match
    Runtime_acp_error.rpc_error ~method_name:"session/prompt" ~code:(-32602)
      ~message:"Invalid params" ~data
  with
  | Runtime_acp_error.Rpc_error
      { refusal =
          Some
            (Agent_core.Retry.Signal_context_overflow
               { message = "Invalid params"; limit = None })
      ; _
      } -> ()
  | Runtime_acp_error.Rpc_error _
  | Runtime_acp_error.Invalid_config _
  | Runtime_acp_error.Login_missing
  | Runtime_acp_error.Spawn_refused _
  | Runtime_acp_error.Protocol_error _
  | Runtime_acp_error.Timeout _
  | Runtime_acp_error.Process_exited _
  | Runtime_acp_error.Host_turn_failed _
  | Runtime_acp_error.Client_closed
  | Runtime_acp_error.Message_over_client_limit _ ->
    fail "expected Muse inputTooLarge RPC error to classify as Signal_context_overflow"
;;

let () =
  run "ACP retained results"
    [ "prompt",
      [ test_case "both start channels keep history and recoverable results" `Quick test_start
      ; test_case "a held address is not the complete text" `Quick test_new_run_can_deliver_text
      ; test_case "only a measured overrun triggers a switch" `Quick test_boundaries
      ; test_case "resume uses the actual delta and settles the new digest" `Quick test_resume
      ; test_case "a new run still over the limit revalidates the held address" `Quick
          test_new_run_still_over
      ; test_case "a fresh fallback ignores an oversized resume" `Quick test_resume_fallback
      ; test_case "the reader follows the prepared tools" `Quick test_reader_follows_hook
      ; test_case "a failed blob write keeps the results inline" `Quick test_failed_write
      ; test_case "an optional prior yields before history is cut" `Quick test_defer_before_history_cut
      ; test_case "history shrinks after results and the floor is refused" `Quick test_cuts_and_floor
      ; test_case "stdout NDJSON reader enforces ceiling explicitly" `Quick test_ndjson_line_ceiling
      ; test_case "Muse inputTooLarge RPC error classifies as context overflow" `Quick
          test_muse_input_too_large_rpc_error
      ]
    ]
;;
