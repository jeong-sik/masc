(* Unit tests for the turn-local tool-call accumulator. The persist site reads
   this to fill [append_turn_result ~tool_calls]; before it existed the argument
   was never passed, so history rows carried no tool rows and a reload lost the
   tool timeline the live stream had shown. *)

open Alcotest

module A = Masc.Keeper_stream_tool_accum
module S = Agent_core.Llm_provider.Complete_stream_acc

let start_runtime_attempt t =
  ignore
    (A.start_runtime_attempt t
      : Masc.Keeper_chat_events.runtime_attempt_scope_disposition)
;;

let record_execution_id ?(turn = 0) ?(planned_index = 0) t ~tool_call_id
    ~execution_id =
  A.record_execution_id t ~tool_call_id ~turn ~planned_index ~execution_id
  |> Result.map ignore
;;

let seal_turn ?(turn = 0) ?source_tool_use_count t source_tool_use_ordinals =
  let admitted_tool_sources =
    List.mapi
      (fun planned_index source_tool_use_ordinal ->
         { Agent_core.Hooks.planned_index; source_tool_use_ordinal; name_resolution = Agent_core.Hooks.Registered_name })
      source_tool_use_ordinals
  in
  let source_tool_use_count =
    Option.value ~default:(List.length source_tool_use_ordinals)
      source_tool_use_count
  in
  let tool_source_map : Agent_core.Hooks.admitted_tool_source_map =
    { admitted_tool_sources; source_tool_use_count }
  in
  match A.seal_turn t ~turn ~tool_source_map with
  | Ok _ -> ()
  | Error detail -> fail detail
;;

let tool_call = testable
  (fun fmt (c : Masc.Keeper_chat_store.tool_call) ->
     Format.fprintf fmt "{id=%s; execution=%s; name=%s; args=%s}" c.call_id
       (Option.fold ~none:"-" ~some:Ids.Execution_id.to_string c.execution_id)
       c.call_name c.args)
  (fun (a : Masc.Keeper_chat_store.tool_call) b ->
     String.equal a.call_id b.call_id
     && Option.equal Ids.Execution_id.equal a.execution_id b.execution_id
     && String.equal a.call_name b.call_name
     && String.equal a.args b.args)

let start ~index ~tool_id ~tool_name =
  Agent_core.Types.ContentBlockStart
    { index; content_type = "tool_use"; tool_id; tool_name }

let json_delta ~index fragment =
  Agent_core.Types.ContentBlockDelta
    { index; delta = Agent_core.Types.InputJsonDelta fragment }

let json_snapshot ~index snapshot =
  Agent_core.Types.ContentBlockDelta
    { index; delta = Agent_core.Types.InputJsonSnapshot snapshot }

let stop ~index = Agent_core.Types.ContentBlockStop { index }

let message_start id =
  Agent_core.Types.MessageStart { id; model = "test-model"; usage = None }
;;

let message_stop_reason =
  Agent_core.Types.MessageDelta
    { stop_reason = Some Agent_core.Types.StopToolUse; usage = None }
;;

(* Unlike [start], this does not hardcode content_type = "tool_use" — it
   represents a genuinely non-tool content block (e.g. text/thinking), which
   carries no tool identity because it is not a tool block at all. *)
let non_tool_start ~index ~content_type =
  Agent_core.Types.ContentBlockStart
    { index; content_type; tool_id = None; tool_name = None }

let media_delta ~index data =
  Agent_core.Types.ContentBlockDelta
    { index
    ; delta =
        Agent_core.Types.MediaDelta
          { media_type = "image/png"; source = Agent_core.Llm_provider.Types.Base64 data }
    }

let test_fragments_concatenate_in_order () =
  let t = A.create () in
  A.on_event t (start ~index:0 ~tool_id:(Some "call-1") ~tool_name:(Some "WebSearch"));
  A.on_event t (json_delta ~index:0 "{\"query\":");
  A.on_event t (json_delta ~index:0 "\"masc\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "one call with joined args"
    [ { call_id = "call-1"; execution_id = None; call_name = "WebSearch"; args = "{\"query\":\"masc\"}" } ]
    (A.to_tool_calls t)

(* The provider sends a snapshot as the whole argument object, so appending it
   to the fragments already seen would duplicate them. *)
let test_snapshot_replaces_fragments () =
  let t = A.create () in
  A.on_event t (start ~index:0 ~tool_id:(Some "call-2") ~tool_name:(Some "WebFetch"));
  A.on_event t (json_delta ~index:0 "{\"url\":\"partial");
  A.on_event t (json_snapshot ~index:0 "{\"url\":\"https://example.com\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "snapshot wins"
    [ { call_id = "call-2"; execution_id = None; call_name = "WebFetch"; args = "{\"url\":\"https://example.com\"}" } ]
    (A.to_tool_calls t)

let test_parallel_blocks_keep_provider_order () =
  let t = A.create () in
  A.on_event t (start ~index:0 ~tool_id:(Some "call-a") ~tool_name:(Some "WebSearch"));
  A.on_event t (start ~index:1 ~tool_id:(Some "call-b") ~tool_name:(Some "WebFetch"));
  A.on_event t (json_delta ~index:1 "{\"b\":1}");
  A.on_event t (json_delta ~index:0 "{\"a\":1}");
  (* Finalize out of order: the result still reads in the order the provider
     opened the blocks, which is the order the transcript renders. *)
  A.on_event t (stop ~index:1);
  A.on_event t (stop ~index:0);
  check (list string) "provider order"
    [ "call-a"; "call-b" ]
    (List.map (fun (c : Masc.Keeper_chat_store.tool_call) -> c.call_id) (A.to_tool_calls t))

let test_log_commit_attaches_canonical_execution_identity () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "provider-call") ~tool_name:(Some "Edit"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"a.ml\"}");
  A.on_event t (stop ~index:0);
  seal_turn t [ 0 ];
  let execution_id = Ids.Execution_id.of_string "exec-canonical" in
  (match record_execution_id t ~tool_call_id:"provider-call" ~execution_id with
   | Ok () -> ()
   | Error detail -> fail detail);
  check (list tool_call) "provider and canonical identities remain separate"
    [ { call_id = "provider-call"
      ; execution_id = Some execution_id
      ; call_name = "Edit"
      ; args = "{\"path\":\"a.ml\"}"
      }
    ]
    (A.to_tool_calls t)
;;

let test_tool_occurrence_keeps_the_start_message_identity () =
  List.iter (fun (message_id,expected) ->
    let t = A.create () in
    Option.iter (fun id -> A.on_event t (message_start id)) message_id;
    A.on_event t (start ~index:0 ~tool_id:(Some "call") ~tool_name:(Some "Read"));
    A.on_event t (stop ~index:0);
    seal_turn t [0];
    match A.record_execution_id t ~tool_call_id:"call" ~turn:0 ~planned_index:0
        ~execution_id:(Ids.Execution_id.of_string "exec-message-identity") with
    | Error detail -> fail detail
    | Ok occurrence ->
      check (option string) "raw nonblank id or no provider id" expected
        occurrence.provider_message_id)
    [ None,None; Some "",None; Some " \t\n",None;
      Some "  provider-id \t",Some "  provider-id \t" ]
;;

let test_unknown_result_identity_is_not_attached_by_position () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "provider-call") ~tool_name:(Some "Edit"));
  A.on_event t (stop ~index:0);
  seal_turn t [ 0 ];
  match
    record_execution_id t ~tool_call_id:"another-call"
      ~execution_id:(Ids.Execution_id.of_string "exec-wrong")
  with
  | Error _ -> ()
  | Ok () -> fail "an unknown provider id was attached by position"
;;

let test_parallel_duplicate_ids_join_by_planned_occurrence () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "call-duplicate") ~tool_name:(Some "Read"));
  A.on_event t
    (start ~index:1 ~tool_id:(Some "call-duplicate") ~tool_name:(Some "Write"));
  A.on_event t (stop ~index:1);
  A.on_event t (stop ~index:0);
  let approval index = A.planned_occurrence t ~tool_call_id:"call-duplicate" ~turn:0 ~planned_index:index in
  check bool "an unsealed plan cannot associate an approval" true (Result.is_error (approval 0));
  seal_turn t [ 0; 1 ];
  let before = A.to_tool_calls t in
  let first = Result.get_ok (approval 0) and second = Result.get_ok (approval 1) in
  check bool "same provider id has distinct approval coordinates" true (first <> second);
  check bool "missing and conflicting coordinates never match a card" true
    (Result.is_error (approval 2)
     && Result.is_error (A.planned_occurrence t ~tool_call_id:"other" ~turn:0 ~planned_index:0));
  check (list tool_call) "locating approvals does not record executions" before (A.to_tool_calls t);
  (* The second call may finish first. Planned occurrence, not provider id,
     selects its exact row. *)
  (match
     A.record_execution_id ~planned_index:1 ~turn:0 t ~tool_call_id:"call-duplicate"
       ~execution_id:(Ids.Execution_id.of_string "exec-second")
   with
   | Ok row -> check bool "only the second approval receives the first result" true (row = second)
   | Error detail -> fail detail);
  let first_execution = Ids.Execution_id.of_string "exec-first" in
  (match
     A.record_execution_id ~planned_index:0 ~turn:0 t ~tool_call_id:"call-duplicate"
       ~execution_id:first_execution
   with
   | Ok row -> check bool "the first approval receives its own result" true (row = first)
   | Error detail -> fail detail);
  check (list tool_call) "duplicate provider ids retain exact executions"
    [ { call_id = "call-duplicate"
      ; execution_id = Some first_execution
      ; call_name = "Read"
      ; args = ""
      }
    ; { call_id = "call-duplicate"
      ; execution_id = Some (Ids.Execution_id.of_string "exec-second")
      ; call_name = "Write"
      ; args = ""
      }
    ]
    (A.to_tool_calls t)
;;

let test_later_duplicate_keeps_an_attached_identity () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "call-reused") ~tool_name:(Some "Read"));
  A.on_event t
    (start ~index:1 ~tool_id:(Some "call-reused") ~tool_name:(Some "Write"));
  A.on_event t (stop ~index:1);
  A.on_event t (stop ~index:0);
  seal_turn t [ 0; 1 ];
  let execution_id = Ids.Execution_id.of_string "exec-first" in
  (match record_execution_id t ~tool_call_id:"call-reused" ~execution_id with
   | Ok () -> ()
   | Error detail -> fail detail);
  check (list tool_call) "later reuse cannot revoke the committed join"
    [ { call_id = "call-reused"
      ; execution_id = Some execution_id
      ; call_name = "Read"
      ; args = ""
      }
    ; { call_id = "call-reused"
      ; execution_id = None
      ; call_name = "Write"
      ; args = ""
      }
    ]
    (A.to_tool_calls t)
;;

let test_execution_identity_cannot_be_overwritten () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "call-once") ~tool_name:(Some "Read"));
  A.on_event t (stop ~index:0);
  seal_turn t [ 0 ];
  let first = Ids.Execution_id.of_string "exec-first" in
  let second = Ids.Execution_id.of_string "exec-second" in
  (match record_execution_id t ~tool_call_id:"call-once" ~execution_id:first with
   | Ok () -> ()
   | Error detail -> fail detail);
  match record_execution_id t ~tool_call_id:"call-once" ~execution_id:second with
  | Error _ -> ()
  | Ok () -> fail "a second result overwrote the canonical execution identity"
;;

let test_provider_id_reuse_in_later_turn_keeps_both_executions () =
  let t = A.create () in
  let first = Ids.Execution_id.of_string "exec-turn-0" in
  let second = Ids.Execution_id.of_string "exec-turn-1" in
  A.on_event t (message_start "message-0");
  A.on_event t
    (start ~index:0 ~tool_id:(Some "reused-provider-id") ~tool_name:(Some "Read"));
  A.on_event t (stop ~index:0);
  A.on_event t message_stop_reason;
  A.on_event t Agent_core.Types.MessageStop;
  seal_turn ~turn:0 t [ 0 ];
  (match
     record_execution_id ~turn:0 ~planned_index:0 t
       ~tool_call_id:"reused-provider-id" ~execution_id:first
   with
   | Ok () -> ()
   | Error detail -> fail detail);
  A.on_event t (message_start "message-1");
  A.on_event t
    (start ~index:0 ~tool_id:(Some "reused-provider-id") ~tool_name:(Some "Write"));
  A.on_event t (stop ~index:0);
  A.on_event t message_stop_reason;
  A.on_event t Agent_core.Types.MessageStop;
  seal_turn ~turn:1 t [ 0 ];
  (match
     record_execution_id ~turn:1 ~planned_index:0 t
       ~tool_call_id:"reused-provider-id" ~execution_id:second
   with
   | Ok () -> ()
   | Error detail -> fail detail);
  check (list tool_call) "provider identity is scoped by streamed turn"
    [ { call_id = "reused-provider-id"
      ; execution_id = Some first
      ; call_name = "Read"
      ; args = ""
      }
    ; { call_id = "reused-provider-id"
      ; execution_id = Some second
      ; call_name = "Write"
      ; args = ""
      }
    ]
    (A.to_tool_calls t)
;;

let test_providerless_call_is_not_execution_authority () =
  let t = A.create () in
  A.on_event t (message_start "message-providerless");
  A.on_event t
    (start ~index:0 ~tool_id:None ~tool_name:(Some "Read"));
  A.on_event t (stop ~index:0);
  (match
     A.seal_turn t ~turn:0
       ~tool_source_map:
         { admitted_tool_sources =
             [ { Agent_core.Hooks.planned_index = 0
               ; name_resolution = Agent_core.Hooks.Registered_name
               ; source_tool_use_ordinal = 0
               }
             ]
         ; source_tool_use_count = 1
         }
   with
   | Error _ -> ()
   | Ok _ -> fail "providerless streamed ToolUse became execution authority");
  check (list tool_call) "providerless call is omitted" [] (A.to_tool_calls t)
;;

let test_blank_provider_message_ids_open_distinct_scopes () =
  let t = A.create () in
  let emit ~turn ~name ~execution =
    let tool_call_id = "call-" ^ execution in
    A.on_event t (message_start "");
    A.on_event t
      (start ~index:0 ~tool_id:(Some tool_call_id) ~tool_name:(Some name));
    A.on_event t (stop ~index:0);
    A.on_event t message_stop_reason;
    A.on_event t Agent_core.Types.MessageStop;
    seal_turn ~turn t [ 0 ];
    match
      record_execution_id ~turn t ~tool_call_id
        ~execution_id:(Ids.Execution_id.of_string execution)
    with
    | Ok () -> ()
    | Error detail -> fail detail
  in
  emit ~turn:0 ~name:"Read" ~execution:"exec-blank-message-0";
  emit ~turn:1 ~name:"Write" ~execution:"exec-blank-message-1";
  check (list string) "blank provider message ids do not collapse turns"
    [ "exec-blank-message-0"; "exec-blank-message-1" ]
    (A.to_tool_calls t
     |> List.filter_map (fun (call : Masc.Keeper_chat_store.tool_call) ->
       Option.map Ids.Execution_id.to_string call.execution_id))
;;

let test_invalid_tool_start_poisons_the_provider_scope () =
  let t = A.create () in
  A.on_event t (message_start "message-invalid-first");
  A.on_event t
    (start ~index:0 ~tool_id:(Some "invalid") ~tool_name:None);
  A.on_event t (stop ~index:0);
  A.on_event t
    (start ~index:1 ~tool_id:(Some "valid") ~tool_name:(Some "Read"));
  A.on_event t (stop ~index:1);
  (match
     A.seal_turn t ~turn:0
       ~tool_source_map:
         { admitted_tool_sources =
             [ { Agent_core.Hooks.planned_index = 0
               ; name_resolution = Agent_core.Hooks.Registered_name
               ; source_tool_use_ordinal = 0
               }
             ]
         ; source_tool_use_count = 1
         }
   with
   | Error _ -> ()
   | Ok _ -> fail "a later call escaped the invalid provider scope");
  check (list tool_call) "invalid scope persists no tool rows" [] (A.to_tool_calls t)
;;

(* A liveness timeout ends the attempt it interrupts. The tool rows of that
   scope leave the projection, while a scope sealed before it keeps its rows. *)
let test_timeout_invalidates_only_the_current_scope () =
  let call_ids t =
    A.to_tool_calls t
    |> List.map (fun (call : Masc.Keeper_chat_store.tool_call) -> call.call_id)
  in
  let t = A.create () in
  start_runtime_attempt t;
  A.on_event t (start ~index:0 ~tool_id:(Some "call-kept") ~tool_name:(Some "Read"));
  A.on_event t (json_snapshot ~index:0 {|{"path":"kept.ml"}|});
  A.on_event t (stop ~index:0);
  seal_turn ~turn:0 t [ 0 ];
  start_runtime_attempt t;
  A.on_event t
    (start ~index:0 ~tool_id:(Some "call-timed-out") ~tool_name:(Some "WebSearch"));
  A.on_event t (json_delta ~index:0 {|{"query":"masc"}|});
  A.on_event t (stop ~index:0);
  check (list string) "both scopes project their rows before the timeout"
    [ "call-kept"; "call-timed-out" ] (call_ids t);
  A.on_event t (Agent_core.Types.Timeout "idle timeout after 120.0s");
  check (list string) "the timed-out scope persists no tool rows; the sealed scope keeps its row"
    [ "call-kept" ] (call_ids t)
;;

let test_open_message_start_replay_keeps_scope_and_fragments () =
  let t = A.create () in
  A.on_event t (message_start "message-replay-open");
  A.on_event t
    (start ~index:0 ~tool_id:(Some "provider-open") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":");
  A.on_event t (message_start "message-replay-open");
  A.on_event t (json_delta ~index:0 "\"a.ml\"}");
  A.on_event t (stop ~index:0);
  seal_turn t [ 0 ];
  let execution_id = Ids.Execution_id.of_string "exec-open-replay" in
  (match
     record_execution_id t ~tool_call_id:"provider-open" ~execution_id
   with
   | Ok () -> ()
   | Error detail -> fail detail);
  check (list tool_call) "replayed prelude stays in the original scope"
    [ { call_id = "provider-open"
      ; execution_id = Some execution_id
      ; call_name = "Read"
      ; args = "{\"path\":\"a.ml\"}"
      }
    ]
    (A.to_tool_calls t)
;;

let test_full_message_replay_is_quarantined () =
  let t = A.create () in
  let emit_message () =
    A.on_event t (message_start "message-full-replay");
    A.on_event t
      (start ~index:0 ~tool_id:(Some "provider-full") ~tool_name:(Some "Read"));
    A.on_event t (json_delta ~index:0 "{\"path\":\"a.ml\"}");
    A.on_event t (stop ~index:0);
    A.on_event t message_stop_reason;
    A.on_event t Agent_core.Types.MessageStop
  in
  emit_message ();
  emit_message ();
  (match A.seal_turn t ~turn:0 ~tool_source_map:{ admitted_tool_sources = [];
                                                   source_tool_use_count = 1 } with
   | Error _ -> ()
   | Ok _ -> fail "a block start after stop became execution authority");
  check (list tool_call) "closed occurrence replay is omitted" []
    (A.to_tool_calls t)
;;

let test_blank_message_id_replays_unsealed_scope () =
  let open_replay = A.create () in
  A.on_event open_replay (message_start "");
  A.on_event open_replay
    (start ~index:0 ~tool_id:(Some "blank-open") ~tool_name:(Some "Read"));
  A.on_event open_replay (json_delta ~index:0 "{\"path\":");
  A.on_event open_replay (message_start "");
  A.on_event open_replay (json_delta ~index:0 "\"a.ml\"}");
  A.on_event open_replay (stop ~index:0);
  seal_turn open_replay [ 0 ];
  check (list tool_call) "blank open replay retains its fragments"
    [ { call_id = "blank-open"
      ; execution_id = None
      ; call_name = "Read"
      ; args = "{\"path\":\"a.ml\"}"
      }
    ]
    (A.to_tool_calls open_replay);
  let full_replay = A.create () in
  let emit () =
    A.on_event full_replay (message_start "");
    A.on_event full_replay
      (start ~index:0 ~tool_id:(Some "blank-full") ~tool_name:(Some "Read"));
    A.on_event full_replay (json_delta ~index:0 "{}");
    A.on_event full_replay (stop ~index:0);
    A.on_event full_replay message_stop_reason;
    A.on_event full_replay Agent_core.Types.MessageStop
  in
  emit ();
  emit ();
  (match
     A.seal_turn full_replay ~turn:0
       ~tool_source_map:{ admitted_tool_sources = []; source_tool_use_count = 1 }
   with
   | Error _ -> ()
   | Ok _ -> fail "blank full replay became execution authority");
  check int "blank full replay is quarantined" 0
    (List.length (A.to_tool_calls full_replay))
;;

let test_blank_message_id_does_not_cross_runtime_attempts () =
  let t = A.create () in
  start_runtime_attempt t;
  A.on_event t (message_start "");
  A.on_event t
    (start ~index:0 ~tool_id:(Some "blank-attempt") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"stale");
  start_runtime_attempt t;
  A.on_event t (message_start "");
  A.on_event t
    (start ~index:0 ~tool_id:(Some "blank-attempt") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"fresh.ml\"}");
  A.on_event t (stop ~index:0);
  seal_turn t [ 0 ];
  let execution_id = Ids.Execution_id.of_string "exec-fresh-attempt" in
  (match
     record_execution_id t ~tool_call_id:"blank-attempt" ~execution_id
   with
   | Ok () -> ()
   | Error detail -> fail detail);
  check (list tool_call) "failed-attempt fragments are not reused"
    [ { call_id = "blank-attempt"
      ; execution_id = Some execution_id
      ; call_name = "Read"
      ; args = "{\"path\":\"fresh.ml\"}"
      }
    ]
    (A.to_tool_calls t)
;;

let test_runtime_attempt_restarts_agent_core_turn_coordinates () =
  let t = A.create () in
  start_runtime_attempt t;
  A.on_event t
    (start ~index:0 ~tool_id:(Some "attempt-first") ~tool_name:(Some "Read"));
  A.on_event t (stop ~index:0);
  seal_turn ~turn:0 t [ 0 ];
  start_runtime_attempt t;
  A.on_event t
    (start ~index:0 ~tool_id:(Some "attempt-second") ~tool_name:(Some "Write"));
  A.on_event t (stop ~index:0);
  seal_turn ~turn:0 t [ 0 ];
  let execution_id = Ids.Execution_id.of_string "exec-second-attempt" in
  (match
     record_execution_id ~turn:0 t ~tool_call_id:"attempt-second" ~execution_id
   with
   | Ok () -> ()
   | Error detail -> fail detail);
  check (list (option string)) "only the active attempt owns the turn coordinate"
    [ None; Some "exec-second-attempt" ]
    (A.to_tool_calls t
     |> List.map (fun (call : Masc.Keeper_chat_store.tool_call) ->
       Option.map Ids.Execution_id.to_string call.execution_id))
;;

let test_empty_unsealed_message_start_opens_retry_scope () =
  let t = A.create () in
  start_runtime_attempt t;
  A.on_event t (message_start "overflowed-attempt");
  A.on_event t (message_start "shrunk-retry");
  check int "retry starts a distinct stream scope" 1
    (A.current_stream_scope t);
  A.on_event t
    (start ~index:0 ~tool_id:(Some "retry-call") ~tool_name:(Some "Read"));
  A.on_event t (json_snapshot ~index:0 {|{"path":"fresh.ml"}|});
  A.on_event t (stop ~index:0);
  (match A.close_turn_without_sources t ~turn:0 with
   | Ok () -> ()
   | Error detail -> fail detail);
  check (list string) "only the retry tool is delivery evidence"
    [ "retry-call" ]
    (A.to_tool_calls t
     |> List.map (fun (call : Masc.Keeper_chat_store.tool_call) -> call.call_id))
;;

let test_scope_advances_across_retry_seal_and_attempt () =
  let t = A.create () in
  start_runtime_attempt t;
  check int "first attempt keeps the initial scope" 0 (A.current_stream_scope t);
  A.on_event t (message_start "original");
  A.on_event t (message_start "retry");
  check int "empty prelude retry advances scope" 1 (A.current_stream_scope t);
  A.on_event t (start ~index:0 ~tool_id:(Some "retry") ~tool_name:(Some "Read"));
  A.on_event t (stop ~index:0);
  (match A.close_turn_without_sources t ~turn:0 with
   | Ok () -> ()
   | Error detail -> fail detail);
  A.on_event t (message_start "after-seal");
  check int "the next event after a seal advances scope" 2 (A.current_stream_scope t);
  start_runtime_attempt t;
  check int "a new runtime attempt advances scope" 3 (A.current_stream_scope t)
;;

let test_message_start_after_stream_progress_remains_invalid () =
  let t = A.create () in
  start_runtime_attempt t;
  A.on_event t (message_start "first-attempt");
  A.on_event t
    (Agent_core.Types.ContentBlockDelta
       { index = 0; delta = Agent_core.Types.TextDelta "observed" });
  A.on_event t (message_start "conflicting-attempt");
  check int "observed output remains in the original scope" 0
    (A.current_stream_scope t);
  match A.close_turn_without_sources t ~turn:0 with
  | Error _ -> ()
  | Ok () -> fail "observed output allowed an implicit retry scope"
;;

(* The transport opens a second response when the first was cut before its
   answer and the request went out again. *)
let test_a_response_opened_again_keeps_its_own_rows () =
  List.iter (fun cut ->
    let t = A.create () in
    start_runtime_attempt t;
    A.on_event t Agent_core.Types.Connected;
    A.on_event t (message_start "cut");
    List.iter (A.on_event t) cut;
    A.on_event t Agent_core.Types.Connected;
    check int "the second response has its own scope" 1 (A.current_stream_scope t);
    A.on_event t (message_start "again");
    A.on_event t (start ~index:0 ~tool_id:(Some "call-again") ~tool_name:(Some "Read"));
    A.on_event t (json_snapshot ~index:0 {|{"path":"a.ml"}|});
    A.on_event t (stop ~index:0);
    seal_turn t [ 0 ];
    check (list tool_call) "only the second response's call is saved"
      [ { call_id = "call-again"; execution_id = None; call_name = "Read"
        ; args = {|{"path":"a.ml"}|} } ]
      (A.to_tool_calls t))
    [ [ Agent_core.Types.ContentBlockDelta
          { index = 0; delta = Agent_core.Types.ThinkingDelta "half a thought" } ]
    ; [ Agent_core.Types.Timeout "no first token" ]
    ]
;;

let test_committed_message_replay_is_quarantined () =
  let t = A.create () in
  let emit_message () =
    A.on_event t (message_start "message-committed-replay");
    A.on_event t
      (start ~index:0 ~tool_id:(Some "provider-committed") ~tool_name:(Some "Read"));
    A.on_event t (json_delta ~index:0 "{\"path\":\"a.ml\"}");
    A.on_event t (stop ~index:0);
    A.on_event t message_stop_reason;
    A.on_event t Agent_core.Types.MessageStop
  in
  emit_message ();
  emit_message ();
  (match
     A.seal_turn t ~turn:0
       ~tool_source_map:{ admitted_tool_sources = []; source_tool_use_count = 1 }
   with
   | Error _ -> ()
   | Ok _ -> fail "committed replay became execution authority");
  check (list tool_call) "committed replay is quarantined" [] (A.to_tool_calls t)
;;

let test_producer_occurrence_cannot_settle_twice () =
  let t = A.create () in
  A.on_event t (message_start "message-0");
  A.on_event t
    (start ~index:0 ~tool_id:(Some "provider-a") ~tool_name:(Some "Read"));
  A.on_event t
    (start ~index:1 ~tool_id:(Some "provider-b") ~tool_name:(Some "Write"));
  A.on_event t (stop ~index:0);
  A.on_event t (stop ~index:1);
  seal_turn ~turn:0 t [ 0; 1 ];
  (match
     record_execution_id ~turn:0 ~planned_index:0 t
       ~tool_call_id:"provider-a"
       ~execution_id:(Ids.Execution_id.of_string "exec-a")
   with
   | Ok () -> ()
   | Error detail -> fail detail);
  match
    record_execution_id ~turn:0 ~planned_index:0 t
      ~tool_call_id:"provider-b"
      ~execution_id:(Ids.Execution_id.of_string "exec-b")
  with
  | Error _ -> ()
  | Ok () -> fail "one Agent Core occurrence settled two provider calls"
;;

let test_admission_source_ordinal_survives_unknown_middle_call () =
  let t = A.create () in
  A.on_event t
    (start ~index:1 ~tool_id:(Some "provider-read") ~tool_name:(Some "Read"));
  A.on_event t
    (start ~index:4 ~tool_id:(Some "provider-unknown") ~tool_name:(Some "Unknown"));
  A.on_event t
    (start ~index:7 ~tool_id:(Some "provider-write") ~tool_name:(Some "Write"));
  List.iter (fun index -> A.on_event t (stop ~index)) [ 1; 4; 7 ];
  (* Agent Core admitted Read and Write, so planned 1 retains pre-admission
     ToolUse ordinal 2 even though the middle call never executes. *)
  seal_turn ~source_tool_use_count:3 t [ 0; 2 ];
  let execution_id = Ids.Execution_id.of_string "exec-write" in
  (match
     record_execution_id ~planned_index:1 t ~tool_call_id:"provider-write"
       ~execution_id
   with
   | Ok () -> ()
   | Error detail -> fail detail);
  check
    (list (option string))
    "only the exact surviving occurrence receives the canonical id"
    [ None; None; Some "exec-write" ]
    (A.to_tool_calls t
     |> List.map (fun (call : Masc.Keeper_chat_store.tool_call) ->
       Option.map Ids.Execution_id.to_string call.execution_id))
;;

let test_official_turn_without_sources_stays_delivery_only () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "official-call") ~tool_name:(Some "Read"));
  A.on_event t (stop ~index:0);
  A.on_event t
    (Agent_core.Types.MessageDelta
       { stop_reason = Some Agent_core.Types.EndTurn; usage = None });
  A.on_event t Agent_core.Types.MessageStop;
  (match A.close_turn_without_sources t ~turn:0 with
   | Ok () -> ()
   | Error detail -> fail detail);
  (match
     record_execution_id t ~tool_call_id:"official-call"
       ~execution_id:(Ids.Execution_id.of_string "exec-unavailable")
   with
   | Error _ -> ()
   | Ok () -> fail "an unavailable official-client source mapping was guessed");
  check
    (list (option string))
    "delivery evidence remains visible without a canonical join"
    [ None ]
    (A.to_tool_calls t
     |> List.map (fun (call : Masc.Keeper_chat_store.tool_call) ->
       Option.map Ids.Execution_id.to_string call.execution_id))
;;

let test_official_close_still_validates_stream_integrity () =
  let unfinalized = A.create () in
  A.on_event unfinalized
    (start ~index:0 ~tool_id:(Some "open") ~tool_name:(Some "Read"));
  (match A.close_turn_without_sources unfinalized ~turn:0 with
   | Error _ -> ()
   | Ok () -> fail "official close accepted an unfinalized streamed tool");
  let quarantined = A.create () in
  let emit args =
    A.on_event quarantined
      (start ~index:0 ~tool_id:(Some "replay") ~tool_name:(Some "Read"));
    A.on_event quarantined (json_delta ~index:0 args);
    A.on_event quarantined (stop ~index:0)
  in
  emit "{\"path\":\"a.ml\"}";
  emit "{\"path\":\"b.ml\"}";
  (match A.close_turn_without_sources quarantined ~turn:0 with
   | Error _ -> ()
   | Ok () -> fail "official close accepted a quarantined occurrence")
;;

let test_pre_admission_tool_inventory_is_exact () =
  let source_map ~count admitted_tool_sources :
      Agent_core.Hooks.admitted_tool_source_map =
    { admitted_tool_sources; source_tool_use_count = count }
  in
  let missing = A.create () in
  (match A.seal_turn missing ~turn:0 ~tool_source_map:(source_map ~count:1 []) with
   | Error _ -> ()
   | Ok _ -> fail "a missing streamed ToolUse satisfied the typed inventory");
  let extra = A.create () in
  A.on_event extra
    (start ~index:0 ~tool_id:(Some "extra") ~tool_name:(Some "Read"));
  A.on_event extra (stop ~index:0);
  (match A.seal_turn extra ~turn:0 ~tool_source_map:(source_map ~count:0 []) with
   | Error _ -> ()
   | Ok _ -> fail "an extra streamed ToolUse satisfied an empty inventory");
  let all_rejected = A.create () in
  A.on_event all_rejected
    (start ~index:0 ~tool_id:(Some "rejected") ~tool_name:(Some "Unknown"));
  A.on_event all_rejected (stop ~index:0);
  (match
     A.seal_turn all_rejected ~turn:0
       ~tool_source_map:(source_map ~count:1 [])
   with
   | Ok [] -> ()
   | Ok (_ :: _) -> fail "all-rejected admission emitted a recovered name"
   | Error detail -> fail detail);
  check int "all-rejected delivery evidence remains exact" 1
    (List.length (A.to_tool_calls all_rejected))
;;

let test_closed_tool_start_is_quarantined () =
  let t = A.create () in
  let emit args =
    A.on_event t
      (start ~index:0 ~tool_id:(Some "replay-call") ~tool_name:(Some "Read"));
    A.on_event t (json_delta ~index:0 args);
    A.on_event t (stop ~index:0)
  in
  emit "{\"path\":\"a.ml\"}";
  emit "{\"path\":\"b.ml\"}";
  (match A.take_protocol_errors t with
   | [ kind, occurrence, detail ] ->
     check string "typed quarantine kind" "tool_start_duplicate_index"
       (Masc.Keeper_chat_events.stream_protocol_error_kind_to_string kind);
     check int "quarantine scope" 0 occurrence.stream_scope;
     check int "quarantine block" 0 occurrence.block_index;
     check (option string) "provider correlation is not invented" None
       occurrence.provider_message_id;
     check string "exact closed-start diagnostic"
       "tool block start arrived after stop at stream_scope=0 block_index=0"
       detail
   | errors -> failf "expected one typed protocol error, got %d" (List.length errors));
  check (list tool_call) "drifted replay is not persisted" [] (A.to_tool_calls t)
;;

let test_canonical_execution_cannot_own_two_stream_occurrences () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "call-a") ~tool_name:(Some "Read"));
  A.on_event t
    (start ~index:1 ~tool_id:(Some "call-b") ~tool_name:(Some "Write"));
  A.on_event t (stop ~index:0);
  A.on_event t (stop ~index:1);
  seal_turn t [ 0; 1 ];
  let execution_id = Ids.Execution_id.of_string "exec-shared" in
  (match record_execution_id t ~tool_call_id:"call-a" ~execution_id with
   | Ok () -> ()
   | Error detail -> fail detail);
  match
    record_execution_id ~planned_index:1 t ~tool_call_id:"call-b" ~execution_id
  with
  | Error _ -> ()
  | Ok () -> fail "one canonical execution owned two streamed occurrences"
;;

let test_seal_rejects_unfinalized_tool_block () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "open-call") ~tool_name:(Some "Read"));
  let tool_source_map : Agent_core.Hooks.admitted_tool_source_map =
    { admitted_tool_sources =
        [ { Agent_core.Hooks.planned_index = 0; name_resolution = Agent_core.Hooks.Registered_name
               ; source_tool_use_ordinal = 0 } ]
    ; source_tool_use_count = 1
    }
  in
  match A.seal_turn t ~turn:0 ~tool_source_map with
  | Error _ -> ()
  | Ok _ -> fail "an open stream block became execution authority"
;;

let test_failure_drops_finalized_unsealed_scope () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "unsealed-call") ~tool_name:(Some "Read"));
  A.on_event t (json_snapshot ~index:0 {|{"path":"partial.ml"}|});
  A.on_event t (stop ~index:0);
  check int "visible before failure" 1 (List.length (A.to_tool_calls t));
  check (list tool_call) "unsealed failure row is quarantined" []
    (A.to_tool_calls_for_failure t)
;;

let test_failure_preserves_sealed_scope () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "sealed-call") ~tool_name:(Some "Read"));
  A.on_event t (json_snapshot ~index:0 {|{"path":"committed.ml"}|});
  A.on_event t (stop ~index:0);
  seal_turn t [ 0 ];
  check (list tool_call) "sealed execution evidence survives outer failure"
    [ { call_id = "sealed-call"
      ; execution_id = None
      ; call_name = "Read"
      ; args = {|{"path":"committed.ml"}|}
      }
    ]
    (A.to_tool_calls_for_failure t)
;;

let test_failure_snapshot_keeps_only_prior_sealed_scopes () =
  let t = A.create () in
  start_runtime_attempt t;
  A.on_event t
    (start ~index:0 ~tool_id:(Some "prior-call") ~tool_name:(Some "Read"));
  A.on_event t (json_snapshot ~index:0 {|{"path":"prior.ml"}|});
  A.on_event t (stop ~index:0);
  seal_turn t [ 0 ];
  start_runtime_attempt t;
  A.on_event t
    (start ~index:0 ~tool_id:(Some "failed-call") ~tool_name:(Some "Write"));
  A.on_event t (json_snapshot ~index:0 {|{"path":"failed.ml"}|});
  A.on_event t (stop ~index:0);
  check (list string) "only prior sealed evidence is persisted"
    [ "prior-call" ]
    (A.to_tool_calls_for_failure t
     |> List.map (fun (call : Masc.Keeper_chat_store.tool_call) -> call.call_id))
;;

let test_fallback_quarantines_prior_unsealed_finalized_scope () =
  let t = A.create () in
  start_runtime_attempt t;
  A.on_event t
    (start ~index:0 ~tool_id:(Some "abandoned-call") ~tool_name:(Some "Read"));
  A.on_event t (json_snapshot ~index:0 {|{"path":"abandoned.ml"}|});
  A.on_event t (stop ~index:0);
  start_runtime_attempt t;
  A.on_event t
    (start ~index:0 ~tool_id:(Some "fallback-call") ~tool_name:(Some "Write"));
  A.on_event t (json_snapshot ~index:0 {|{"path":"fallback.ml"}|});
  A.on_event t (stop ~index:0);
  check (list tool_call) "neither unsealed candidate survives final failure" []
    (A.to_tool_calls_for_failure t)
;;

let test_runtime_attempt_transition_uses_seal_authority () =
  let sealed = A.create () in
  let first = A.start_runtime_attempt sealed in
  check bool "first attempt has no prior scope to abandon" false
    (first = Masc.Keeper_chat_events.Abandon_previous_scope);
  A.on_event sealed
    (start ~index:0 ~tool_id:(Some "sealed-call") ~tool_name:(Some "Read"));
  A.on_event sealed (json_snapshot ~index:0 {|{"path":"sealed.ml"}|});
  A.on_event sealed (stop ~index:0);
  seal_turn sealed [ 0 ];
  let fallback = A.start_runtime_attempt sealed in
  check bool "sealed prior scope is preserved" false
    (fallback = Masc.Keeper_chat_events.Abandon_previous_scope);
  let unsealed = A.create () in
  start_runtime_attempt unsealed;
  A.on_event unsealed
    (start ~index:0 ~tool_id:(Some "unsealed-call") ~tool_name:(Some "Read"));
  A.on_event unsealed (stop ~index:0);
  let fallback = A.start_runtime_attempt unsealed in
  check bool "unsealed finalized prior scope is abandoned" true
    (fallback = Masc.Keeper_chat_events.Abandon_previous_scope)
;;

let test_failure_preserves_official_closed_scope () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "official-call") ~tool_name:(Some "Read"));
  A.on_event t (json_snapshot ~index:0 {|{"path":"official.ml"}|});
  A.on_event t (stop ~index:0);
  (match A.close_turn_without_sources t ~turn:0 with
   | Ok () -> ()
   | Error detail -> fail detail);
  check (list string) "official closed evidence survives outer failure"
    [ "official-call" ]
    (A.to_tool_calls_for_failure t
     |> List.map (fun (call : Masc.Keeper_chat_store.tool_call) -> call.call_id))
;;

let test_duplicate_start_before_payload_is_idempotent () =
  let t = A.create () in
  A.on_event t (start ~index:0 ~tool_id:(Some "call-replayed") ~tool_name:(Some "Read"));
  A.on_event t (start ~index:0 ~tool_id:(Some "call-replayed") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"a.ml\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "empty duplicate start is idempotent"
    [ { call_id = "call-replayed"; execution_id = None; call_name = "Read"; args = "{\"path\":\"a.ml\"}" } ]
    (A.to_tool_calls t)

let test_duplicate_start_after_payload_is_quarantined () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "call-ambiguous") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":");
  A.on_event t
    (start ~index:0 ~tool_id:(Some "call-ambiguous") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "\"a.ml\"}");
  A.on_event t (stop ~index:0);
  (match A.take_protocol_errors t with
   | [ kind, occurrence, _ ] ->
     check string "typed ambiguous-start kind" "tool_start_duplicate_index"
       (Masc.Keeper_chat_events.stream_protocol_error_kind_to_string kind);
     check int "ambiguous start scope" 0 occurrence.stream_scope;
     check int "ambiguous start block" 0 occurrence.block_index
   | errors -> failf "expected one typed protocol error, got %d" (List.length errors));
  check (list tool_call) "ambiguous repeated start is omitted" [] (A.to_tool_calls t)
;;

let test_replayed_completed_block_is_quarantined () =
  let t = A.create () in
  A.on_event t (start ~index:1 ~tool_id:(Some "call-complete") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:1 "{\"path\":\"a.ml\"}");
  A.on_event t (stop ~index:1);
  (* A same-attempt start after stop has no authoritative replay epoch. *)
  A.on_event t (start ~index:1 ~tool_id:(Some "call-complete") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:1 "{\"path\":\"a.ml\"}");
  A.on_event t (stop ~index:1);
  check (list tool_call) "completed replay is quarantined" [] (A.to_tool_calls t)

let test_parallel_blocks_with_same_call_id_stay_delivery_only () =
  let t = A.create () in
  A.on_event t (start ~index:0 ~tool_id:(Some "call-duplicate") ~tool_name:(Some "Read"));
  A.on_event t (start ~index:1 ~tool_id:(Some "call-duplicate") ~tool_name:(Some "Write"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"a.ml\"}");
  A.on_event t (json_delta ~index:1 "{\"path\":\"b.ml\"}");
  A.on_event t (stop ~index:1);
  A.on_event t (stop ~index:0);
  check (list tool_call) "both ambiguous occurrences remain visible"
    [ { call_id = "call-duplicate"; execution_id = None; call_name = "Read"; args = "{\"path\":\"a.ml\"}" }
    ; { call_id = "call-duplicate"; execution_id = None; call_name = "Write"; args = "{\"path\":\"b.ml\"}" }
    ]
    (A.to_tool_calls t)

let test_tool_call_id_is_preserved_before_persistence () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some " call-trimmed ")
       ~tool_name:(Some " Read "));
  A.on_event t (json_delta ~index:0 "{\"path\":\"a.ml\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "persisted id remains the opaque provider identity"
    [ { call_id = " call-trimmed "; execution_id = None; call_name = "Read"; args = "{\"path\":\"a.ml\"}" } ]
    (A.to_tool_calls t)

let test_replay_identity_is_compared_before_trimming () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "call-raw") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":");
  A.on_event t
    (start ~index:0 ~tool_id:(Some " call-raw ") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "\"a.ml\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "whitespace identity drift conflicts like live bridge"
    [] (A.to_tool_calls t)

let test_conflicting_start_cannot_reopen_until_stop () =
  let t = A.create () in
  start_runtime_attempt t;
  A.on_event t (start ~index:0 ~tool_id:(Some "call-a") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"a.ml\"}" );
  (* A conflicting identity invalidates this provider block. A later start at
     the same index must not turn the original fragments into a new call. *)
  A.on_event t (start ~index:0 ~tool_id:(Some "call-b") ~tool_name:(Some "Write"));
  A.on_event t (start ~index:0 ~tool_id:(Some "call-c") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"c.ml\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "conflicted block is dropped" [] (A.to_tool_calls t);
  (* Stop closes the malformed block but does not make its protocol index
     reusable inside the same response. *)
  A.on_event t (start ~index:0 ~tool_id:(Some "call-d") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"d.ml\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "later block after stop remains dropped" []
    (A.to_tool_calls t);
  start_runtime_attempt t;
  A.on_event t (start ~index:0 ~tool_id:(Some "call-e") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"e.ml\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "new attempt may reuse the index"
    [ { call_id = "call-e"; execution_id = None; call_name = "Read"; args = "{\"path\":\"e.ml\"}" } ]
    (A.to_tool_calls t)

(* A tool name is required to render the occurrence. Provider call id is not:
   planned occurrence carries the canonical join. *)
let test_block_without_tool_name_is_dropped () =
  let t = A.create () in
  A.on_event t (start ~index:0 ~tool_id:(Some "call") ~tool_name:None);
  A.on_event t (json_delta ~index:0 "{}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "identityless block dropped" [] (A.to_tool_calls t)

(* MessageStop without a preceding stop reason is terminal-incomplete in the
   canonical producer. It may close local buffers, but cannot become durable
   tool authority. *)
let test_message_stop_without_reason_is_not_tool_authority () =
  let t = A.create () in
  A.on_event t (start ~index:0 ~tool_id:(Some "call-3") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"a.ml\"}");
  A.on_event t Agent_core.Types.MessageStop;
  check (list tool_call) "incomplete terminal omits the tool" [] (A.to_tool_calls t)

let test_stop_before_start_does_not_admit_later_tool () =
  List.iter (fun with_message_stop ->
    let t = A.create () in
    A.on_event t message_stop_reason;
    if with_message_stop then A.on_event t Agent_core.Types.MessageStop;
    A.on_event t (message_start "late-start");
    A.on_event t (start ~index:0 ~tool_id:(Some "late") ~tool_name:(Some "Read"));
    A.on_event t (json_delta ~index:0 "{}");
    A.on_event t (stop ~index:0);
    check (list tool_call) "a start after stop cannot admit a tool" [] (A.to_tool_calls t))
    [false;true]
;;

let test_non_tool_events_are_ignored () =
  let t = A.create () in
  A.on_event t (non_tool_start ~index:0 ~content_type:"text");
  A.on_event t (json_delta ~index:0 "{\"ignored\":true}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "no calls" [] (A.to_tool_calls t)

let test_identity_free_non_tool_start_quarantines_active_tool () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "call-active") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":");
  A.on_event t (non_tool_start ~index:0 ~content_type:"text");
  A.on_event t (json_delta ~index:0 "\"a.ml\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "different non-tool header voids the active call" []
    (A.to_tool_calls t)

(* content_type = "tool_use" with no id/name is the malformed-tool-typed case
   the bridge tombstones (Tool_start_missing_identity). Like every non-identical
   header at an occupied index, it also quarantines an active tool. *)
let test_malformed_tool_use_start_invalidates_active_tool () =
  let t = A.create () in
  A.on_event t
    (start ~index:0 ~tool_id:(Some "call-active") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"a.ml\"}");
  A.on_event t (start ~index:0 ~tool_id:None ~tool_name:None);
  A.on_event t (stop ~index:0);
  check (list tool_call) "malformed tool-use start drops the active call" []
    (A.to_tool_calls t)

(* Fresh evidence beyond the malformed-start review: a valid tool start
   arrives at the same index a malformed tool-use start already tombstoned,
   before that block's own terminator. The bridge keeps the index
   Invalid_tool_block until its stop and never emits Tool_call_start for the
   later valid start; the collector must not open a fresh block either. *)
let test_valid_start_after_malformed_tool_use_on_same_index_is_dropped () =
  let t = A.create () in
  start_runtime_attempt t;
  A.on_event t (start ~index:0 ~tool_id:None ~tool_name:None);
  A.on_event t (start ~index:0 ~tool_id:(Some "call-e") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"e.ml\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "valid start after malformed tool-use start is dropped" []
    (A.to_tool_calls t);
  (* Stop closes the malformed producer block but cannot reuse its index. *)
  A.on_event t (start ~index:0 ~tool_id:(Some "call-f") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"f.ml\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "index remains closed after malformed block's stop" []
    (A.to_tool_calls t);
  start_runtime_attempt t;
  A.on_event t (start ~index:0 ~tool_id:(Some "call-g") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"g.ml\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "new attempt resets malformed occupancy"
    [ { call_id = "call-g"; execution_id = None; call_name = "Read"; args = "{\"path\":\"g.ml\"}" } ]
    (A.to_tool_calls t)

let test_invalid_tool_starts_are_ignored () =
  let t = A.create () in
  (* Blank tool_id or tool_name *)
  A.on_event t (start ~index:0 ~tool_id:(Some "   ") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"a.ml\"}");
  A.on_event t (stop ~index:0);
  (* Non-tool content type carrying identity *)
  A.on_event t (Agent_core.Types.ContentBlockStart
    { index = 1; content_type = "text"; tool_id = Some "call-x"; tool_name = Some "Read" });
  A.on_event t (json_delta ~index:1 "{\"path\":\"b.ml\"}");
  A.on_event t
    (start ~index:1 ~tool_id:(Some "call-y") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:1 "{\"path\":\"y.ml\"}");
  A.on_event t (stop ~index:1);
  check (list tool_call) "invalid starts ignored" [] (A.to_tool_calls t)

(* Canonical streams announce media first. The accumulator still reserves a
   bare MediaDelta index as a defense for direct callers, so malformed input
   cannot create a reload-only tool row. *)
let test_tool_start_on_media_occupied_index_is_dropped () =
  let t = A.create () in
  start_runtime_attempt t;
  A.on_event t (media_delta ~index:0 "iVBORw0KGgo=");
  A.on_event t (start ~index:0 ~tool_id:(Some "call-m") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"a.ml\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "tool start on media index dropped" [] (A.to_tool_calls t);
  (* The stop closes the media block but the protocol index remains occupied. *)
  A.on_event t (start ~index:0 ~tool_id:(Some "call-n") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"b.ml\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "index remains closed after media stop" []
    (A.to_tool_calls t);
  start_runtime_attempt t;
  A.on_event t (start ~index:0 ~tool_id:(Some "call-o") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":\"c.ml\"}");
  A.on_event t (stop ~index:0);
  check (list tool_call) "new attempt may reuse media index"
    [ { call_id = "call-o"; execution_id = None; call_name = "Read"; args = "{\"path\":\"c.ml\"}" } ]
    (A.to_tool_calls t)

let test_media_delta_on_active_tool_block_quarantines_the_call () =
  let t = A.create () in
  A.on_event t (start ~index:0 ~tool_id:(Some "call-t") ~tool_name:(Some "Read"));
  A.on_event t (json_delta ~index:0 "{\"path\":");
  A.on_event t (media_delta ~index:0 "iVBORw0KGgo=");
  A.on_event t (json_delta ~index:0 "\"a.ml\"}");
  A.on_event t (stop ~index:0);
  (match A.take_protocol_errors t with
   | [ kind, occurrence, _ ] ->
     check string "typed media mismatch" "tool_delta_invalid_kind"
       (Masc.Keeper_chat_events.stream_protocol_error_kind_to_string kind);
     check int "media mismatch scope" 0 occurrence.stream_scope;
     check int "media mismatch block" 0 occurrence.block_index
   | errors -> failf "expected one typed protocol error, got %d" (List.length errors));
  check (list tool_call) "tool block with stray media is omitted" []
    (A.to_tool_calls t)

let test_input_delta_after_stop_quarantines_the_call () =
  let t = A.create () in
  A.on_event t (start ~index:0 ~tool_id:(Some "call-late") ~tool_name:(Some "Read"));
  A.on_event t (json_snapshot ~index:0 "{\"path\":\"before.ml\"}");
  A.on_event t (stop ~index:0);
  A.on_event t (json_snapshot ~index:0 "{\"path\":\"after.ml\"}");
  (match A.take_protocol_errors t with
   | [ kind, occurrence, _ ] ->
     check string "typed late args" "tool_args_without_start"
       (Masc.Keeper_chat_events.stream_protocol_error_kind_to_string kind);
     check int "late args scope" 0 occurrence.stream_scope;
     check int "late args block" 0 occurrence.block_index
   | errors -> failf "expected one typed protocol error, got %d" (List.length errors));
  check (list tool_call) "late args quarantine the closed occurrence" []
    (A.to_tool_calls t)

let test_producer_and_keeper_reject_ambiguous_tool_inputs_together () =
  let fixtures =
    [ ( "start after payload"
      , [ start ~index:0 ~tool_id:(Some "cross-start") ~tool_name:(Some "Read")
        ; json_delta ~index:0 "{\"path\":"
        ; start ~index:0 ~tool_id:(Some "cross-start") ~tool_name:(Some "Read")
        ; json_delta ~index:0 "\"after.ml\"}"
        ; stop ~index:0
        ; Agent_core.Types.MessageDelta
            { stop_reason = Some Agent_core.Types.StopToolUse; usage = None }
        ] )
    ; ( "args after stop"
      , [ start ~index:0 ~tool_id:(Some "cross-stop") ~tool_name:(Some "Read")
        ; json_snapshot ~index:0 "{\"path\":\"before.ml\"}"
        ; stop ~index:0
        ; json_snapshot ~index:0 "{\"path\":\"after.ml\"}"
        ; Agent_core.Types.MessageDelta
            { stop_reason = Some Agent_core.Types.StopToolUse; usage = None }
        ] )
    ; ( "different message start"
      , [ message_start "message-a"
        ; start ~index:0 ~tool_id:(Some "cross-message") ~tool_name:(Some "Read")
        ; json_delta ~index:0 "{\"path\":"
        ; message_start "message-b"
        ] )
    ]
  in
  List.iter
    (fun (label, events) ->
       let producer = S.create_stream_acc () in
       let keeper = A.create () in
       List.iter
         (fun event ->
            S.accumulate_event producer event;
            A.on_event keeper event)
         events;
       (match S.finalize_stream_acc producer with
        | Error _ -> ()
        | Ok _ -> fail (label ^ ": producer accepted ambiguous tool input"));
       let tool_source_map : Agent_core.Hooks.admitted_tool_source_map =
         { admitted_tool_sources =
             [ { Agent_core.Hooks.planned_index = 0
               ; name_resolution = Agent_core.Hooks.Registered_name
               ; source_tool_use_ordinal = 0
               }
             ]
         ; source_tool_use_count = 1
         }
       in
       match A.seal_turn keeper ~turn:0 ~tool_source_map with
       | Error _ -> ()
       | Ok _ -> fail (label ^ ": keeper accepted ambiguous tool input"))
    fixtures
;;

let test_non_executable_stop_reasons_keep_live_and_durable_tools_aligned () =
  let module B = Masc.Keeper_chat_agent_core_stream_bridge in
  let module E = Masc.Keeper_chat_events in
  List.iter
    (fun (label, stop_reason, arguments, close_tool) ->
      let keeper = A.create () in
      let bridge = ref (B.empty_state ()) in
      let project event =
        A.on_event keeper event;
        let translated =
          B.translate ~redact_text:Fun.id ~base_dir:(Filename.get_temp_dir_name ())
            ~stream_scope:(A.current_stream_scope keeper) !bridge event
        in
        bridge := translated.bridge_state;
        translated.chat_events
      in
      let prior =
        [ message_start "prior"
        ; start ~index:0 ~tool_id:(Some "prior-call") ~tool_name:(Some "Read")
        ; json_snapshot ~index:0 {|{"path":"prior.md"}|}
        ; stop ~index:0
        ; message_stop_reason
        ; Agent_core.Types.MessageStop
        ]
      in
      List.iter (fun event -> ignore (project event)) prior;
      seal_turn keeper [ 0 ];
      let execution_id = Ids.Execution_id.of_string "exec-prior" in
      (match record_execution_id keeper ~tool_call_id:"prior-call" ~execution_id with
       | Ok () -> () | Error detail -> fail detail);
      let producer = S.create_stream_acc () in
      let events =
        [ message_start "cut"
        ; non_tool_start ~index:0 ~content_type:"text"
        ; Agent_core.Types.ContentBlockDelta
            { index = 0; delta = Agent_core.Types.TextDelta "report draft" }
        ; stop ~index:0
        ; start ~index:2 ~tool_id:(Some "cut-call") ~tool_name:(Some "masc_keeper_delegate")
        ; json_delta ~index:2 arguments
        ]
        @ (if close_tool then [ stop ~index:2 ] else [])
        @ [ Agent_core.Types.MessageDelta { stop_reason = Some stop_reason; usage = None }
          ; Agent_core.Types.MessageStop
          ]
      in
      let emitted =
        List.concat_map
          (fun event ->
             match S.resolve_event producer event with
             | Agent_core.Types.Stream_event_accepted canonical -> project canonical
             | Agent_core.Types.Stream_event_suppressed -> []
             | Agent_core.Types.Stream_event_rejected _ -> fail (label ^ ": rejected fixture"))
          events
      in
      let response =
        match S.finalize_stream_acc producer with
        | Ok response ->
          check bool (label ^ ": terminal reason survives") true
            (response.stop_reason = stop_reason);
          (if stop_reason = Agent_core.Types.MaxTokens then
             match response.content with
             | [ Agent_core.Llm_provider.Types.Text "report draft" ] -> ()
             | _ -> fail (label ^ ": cut tool entered canonical response"));
          response
        | Error _ -> fail (label ^ ": producer lost surviving text")
      in
      let delegate_tool =
        Agent_core.Tool.create ~name:"masc_keeper_delegate" ~description:"admission fixture"
          ~parameters:[]
          (fun _ -> Ok { Agent_core.Types.content = "not executed"; content_blocks = None; _meta = None })
      in
      let admission =
        Agent_core.Agent_tools.admit_tool_use_names
          ~stop_reason:response.stop_reason
          ~unreadable_tool_uses:response.unreadable_tool_uses
          (Agent_core.Agent_tools.build_index [ delegate_tool ])
          response.content
      in
      check int (label ^ ": admission retains no tool inventory") 0
        admission.tool_source_map.source_tool_use_count;
      (match A.seal_turn keeper ~turn:1 ~tool_source_map:admission.tool_source_map with
       | Ok _ -> ()
       | Error detail -> fail (label ^ ": " ^ detail));
      check (list string) (label ^ ": only prior execution persists") [ "prior-call" ]
        (List.map (fun (call : Masc.Keeper_chat_store.tool_call) -> call.call_id)
           (A.to_tool_calls keeper));
      check bool (label ^ ": text remains deliverable") true
        (B.terminal_message_had_text !bridge);
      let quarantines = List.filter_map
        (function E.Agent_core_stream_protocol_error error -> Some error | _ -> None)
        emitted
      in
      (match quarantines with
       | [ { E.kind = E.Sse_stream_incomplete;
             quarantined_occurrence = Some occurrence; _ } ] ->
         check int "cut scope only" (A.current_stream_scope keeper) occurrence.stream_scope;
         check int "exact cut tool" 2 occurrence.block_index
       | errors -> failf "%s: expected one tool quarantine, got %d" label (List.length errors));
      check int (label ^ ": no second failure diagnostic") 0
        (List.length (B.fail_stream !bridge ~reason:"outer failure").chat_events);
      List.iter (fun event -> ignore (project event))
        [ message_start "continuation"
        ; start ~index:0 ~tool_id:(Some "next-call") ~tool_name:(Some "Read")
        ; json_snapshot ~index:0 {|{"path":"next.md"}|}
        ; stop ~index:0
        ; message_stop_reason
        ; Agent_core.Types.MessageStop
        ];
      seal_turn ~turn:2 keeper [ 0 ];
      check (list string) (label ^ ": next response can continue")
        [ "prior-call"; "next-call" ]
        (List.map (fun (call : Masc.Keeper_chat_store.tool_call) -> call.call_id)
           (A.to_tool_calls keeper)))
    [ "MaxTokens with closed parseable tool", Agent_core.Types.MaxTokens, {|{"prompt":"handoff"}|}, true
    ; "MaxTokens with open partial tool", Agent_core.Types.MaxTokens, {|{"prompt":"handoff|}, false
    ; "StopSequence", Agent_core.Types.StopSequence, {|{"prompt":"handoff"}|}, true
    ; "Refusal", Agent_core.Types.Refusal, {|{"prompt":"handoff"}|}, true
    ; "ContentFilter", Agent_core.Types.ContentFilter, {|{"prompt":"handoff"}|}, true
    ; "RepetitionTruncation", Agent_core.Types.RepetitionTruncation, {|{"prompt":"handoff"}|}, true
    ; "PauseTurn", Agent_core.Types.PauseTurn, {|{"prompt":"handoff"}|}, true
    ; "Compaction", Agent_core.Types.Compaction, {|{"prompt":"handoff"}|}, true
    ; "ContextWindowExceeded", Agent_core.Types.ContextWindowExceeded, {|{"prompt":"handoff"}|}, true
    ; "Unknown", Agent_core.Types.Unknown "provider_terminal", {|{"prompt":"handoff"}|}, true
    ]
;;

let test_unfinished_calls_keep_sibling_source_ordinal () =
  let keeper = A.create () in
  let call index id =
    start ~index ~tool_id:(Some id) ~tool_name:(Some "Read")
  in
  let prior =
    [ message_start "prior"
    ; call 0 "prior"
    ; json_snapshot ~index:0 "{}"
    ; stop ~index:0
    ; message_stop_reason
    ; Agent_core.Types.MessageStop
    ]
  in
  List.iter (A.on_event keeper) prior;
  seal_turn keeper [ 0 ];
  let output =
    Agent_core.Types.ResponsesOutputItems
      [ Agent_core.Types.Incomplete_function_call 0
      ; Agent_core.Types.Replay_item (Agent_core.Types.Response_replay.Function_call, [ 1 ])
      ; Agent_core.Types.Incomplete_function_call 2
      ]
  in
  List.iter (A.on_event keeper)
    [ message_start "mixed"
    ; call 0 "open"
    ; json_delta ~index:0 {|{"path":|}
    ; call 1 "kept"
    ; json_snapshot ~index:1 {|{"path":"ok"}|}
    ; stop ~index:1
    ; call 2 "closed"
    ; json_snapshot ~index:2 "{}"
    ; stop ~index:2
    ; output
    ; output
    ; message_stop_reason
    ; Agent_core.Types.MessageStop
    ];
  seal_turn ~turn:1 keeper [ 0 ];
  let execution_id = Ids.Execution_id.of_string "exec-kept" in
  (match record_execution_id ~turn:1 keeper ~tool_call_id:"kept" ~execution_id with
   | Ok () -> ()
   | Error detail -> fail detail);
  check (list tool_call) "prior scope survives and the sibling receives the result"
    [ { call_id = "prior"; execution_id = None; call_name = "Read"; args = "{}" }
    ; { call_id = "kept"; execution_id = Some execution_id; call_name = "Read"
      ; args = {|{"path":"ok"}|} }
    ]
    (A.to_tool_calls keeper)
;;

let test_reconcilable_stop_reasons_keep_tool_blocks () =
  let module B = Masc.Keeper_chat_agent_core_stream_bridge in
  let module E = Masc.Keeper_chat_events in
  List.iter
    (fun (label, stop_reason) ->
      let keeper = A.create () in
      let bridge = ref (B.empty_state ()) in
      let producer = S.create_stream_acc () in
      let events =
        [ message_start "reconciled"
        ; start ~index:0 ~tool_id:(Some "reconciled-call")
            ~tool_name:(Some "masc_keeper_delegate")
        ; json_snapshot ~index:0 {|{"prompt":"handoff"}|}
        ; stop ~index:0
        ; Agent_core.Types.MessageDelta { stop_reason = Some stop_reason; usage = None }
        ; Agent_core.Types.MessageStop
        ]
      in
      let emitted =
        List.concat_map
          (fun event ->
             match S.resolve_event producer event with
             | Agent_core.Types.Stream_event_accepted canonical ->
               A.on_event keeper canonical;
               let translated =
                 B.translate ~redact_text:Fun.id
                   ~base_dir:(Filename.get_temp_dir_name ())
                   ~stream_scope:(A.current_stream_scope keeper) !bridge canonical
               in
               bridge := translated.bridge_state;
               translated.chat_events
             | Agent_core.Types.Stream_event_suppressed -> []
             | Agent_core.Types.Stream_event_rejected _ -> fail (label ^ ": rejected fixture"))
          events
      in
      let response =
        match S.finalize_stream_acc producer with
        | Ok response -> response
        | Error _ -> fail (label ^ ": producer rejected reconcilable tool call")
      in
      check bool (label ^ ": reconciles to tool execution") true
        (response.stop_reason = Agent_core.Types.StopToolUse);
      let delegate_tool =
        Agent_core.Tool.create ~name:"masc_keeper_delegate" ~description:"admission fixture"
          ~parameters:[]
          (fun _ -> Ok { Agent_core.Types.content = "not executed"; content_blocks = None; _meta = None })
      in
      let admission =
        Agent_core.Agent_tools.admit_tool_use_names
          ~stop_reason:response.stop_reason
          ~unreadable_tool_uses:response.unreadable_tool_uses
          (Agent_core.Agent_tools.build_index [ delegate_tool ])
          response.content
      in
      check int (label ^ ": admission keeps one tool") 1
        admission.tool_source_map.source_tool_use_count;
      (match A.seal_turn keeper ~turn:0 ~tool_source_map:admission.tool_source_map with
       | Ok _ -> ()
       | Error detail -> fail (label ^ ": " ^ detail));
      check (list string) (label ^ ": durable tool remains") [ "reconciled-call" ]
        (List.map (fun (call : Masc.Keeper_chat_store.tool_call) -> call.call_id)
           (A.to_tool_calls keeper));
      let quarantines = List.filter_map
        (function E.Agent_core_stream_protocol_error error -> Some error | _ -> None)
        emitted
      in
      check int (label ^ ": bridge does not cut a reconcilable tool") 0
        (List.length quarantines))
    [ "EndTurn", Agent_core.Types.EndTurn
    ; "UnmatchedToolCalls", Agent_core.Types.UnmatchedToolCalls
    ]
;;

let wire_admission ~events_of chunks =
  let module B = Masc.Keeper_chat_agent_core_stream_bridge in
  let keeper = A.create () in
  let bridge = ref (B.empty_state ()) in
  let project event =
    A.on_event keeper event;
    let translated =
      B.translate ~redact_text:Fun.id ~base_dir:(Filename.get_temp_dir_name ())
        ~stream_scope:(A.current_stream_scope keeper) !bridge event
    in
    bridge := translated.bridge_state;
    translated.chat_events
  in
  let producer = S.create_stream_acc () in
  let feed wire =
    List.concat_map
      (fun event ->
         match S.resolve_event producer event with
         | Agent_core.Types.Stream_event_accepted canonical -> project canonical
         | Agent_core.Types.Stream_event_suppressed -> []
         | Agent_core.Types.Stream_event_rejected _ -> fail "OpenAI wire fixture was rejected")
      (events_of wire)
  in
  let emitted = List.concat_map feed chunks in
  let response =
    match S.finalize_stream_acc producer with
    | Ok response -> response
    | Error _ -> fail "OpenAI wire response could not be finalized"
  in
  let delegate_tool =
    Agent_core.Tool.create ~name:"masc_keeper_delegate" ~description:"admission fixture"
      ~parameters:[]
      (fun _ -> Ok { Agent_core.Types.content = "not executed"; content_blocks = None; _meta = None })
  in
  let admission =
    Agent_core.Agent_tools.admit_tool_use_names
      ~stop_reason:response.stop_reason
      ~unreadable_tool_uses:response.unreadable_tool_uses
      (Agent_core.Agent_tools.build_index [ delegate_tool ])
      response.content
  in
  keeper, bridge, emitted, response, admission
;;

let openai_wire_stop_admission finish_reason =
  let state = Agent_core.Llm_provider.Streaming.create_openai_stream_state () in
  let chunk delta finish =
    Yojson.Safe.to_string
      (`Assoc
        [ "id", `String "wire-response"
        ; "model", `String "wire-model"
        ; "choices", `List
            [ `Assoc [ "index", `Int 0; "delta", `Assoc delta; "finish_reason", finish ] ]
        ])
  in
  let events_of wire =
    let parsed =
      Agent_core.Llm_provider.Openai_wire.parse_openai_sse_chunk
        ~streaming_reasoning:Agent_core.Llm_provider.Reasoning_dialect.No_streaming_reasoning wire
    in
    fst (Agent_core.Llm_provider.Streaming.openai_sse_parse_result_to_events state parsed)
  in
  wire_admission ~events_of
    [ chunk [ "content", `String "surviving text" ] `Null
    ; chunk
        [ "tool_calls", `List
            [ `Assoc
                [ "index", `Int 1
                ; "id", `String "wire-call"
                ; "type", `String "function"
                ; "function", `Assoc
                    [ "name", `String "masc_keeper_delegate"
                    ; "arguments", `String {|{"prompt":"handoff"}|}
                    ]
                ]
            ]
        ] `Null
    ; chunk [] (`String finish_reason)
    ; "[DONE]"
    ]
;;

let finished_response_arguments = {|{"prompt":"handoff"}|}

let responses_wire_admission ~completed siblings =
  let module Stream = Agent_core.Llm_provider.Streaming in
  let state = Stream.create_openai_stream_state () in
  let events_of (kind, data) =
    fst (Stream.responses_sse_to_events state (Some kind) (Yojson.Safe.to_string data))
  in
  let call id status arguments =
    `Assoc
      [ "type", `String "function_call"
      ; "id", `String ("fc_" ^ id)
      ; "call_id", `String id
      ; "name", `String "masc_keeper_delegate"
      ; "status", `String status
      ; "arguments", `String arguments
      ]
  in
  let response fields =
    `Assoc [ "response", `Assoc (("id", `String "wire-response") :: fields) ]
  in
  let message =
    `Assoc
      [ "type", `String "message"
      ; "role", `String "assistant"
      ; "content", `List [ `Assoc [ "type", `String "output_text"; "text", `String "checking" ] ]
      ]
  in
  let partial = {|{"prompt":"unfinished"}|} in
  let prefix = [ message; call "cut" "incomplete" partial ] in
  let finished = List.map (fun (id, args) -> call id "completed" args) siblings in
  let output = prefix @ finished in
  let terminal =
    if completed
    then "response.completed", response [ "status", `String "completed"; "output", `List output ]
    else
      "response.incomplete",
      response
        [ "status", `String "incomplete"
        ; "incomplete_details", `Assoc [ "reason", `String "max_output_tokens" ]
        ; "output", `List output
        ]
  in
  (* The cut call opens first. The siblings arrive in reverse output order. *)
  let opened =
    [ "response.created", response [ "model", `String "wire-model" ]
    ; "response.output_item.added",
      `Assoc [ "output_index", `Int 1; "item", call "cut" "in_progress" "" ]
    ; "response.function_call_arguments.delta",
      `Assoc [ "output_index", `Int 1; "item_id", `String "fc_cut"; "delta", `String partial ]
    ]
  in
  let done_items =
    List.mapi
      (fun index item ->
         "response.output_item.done",
         `Assoc [ "output_index", `Int (List.length prefix + index); "item", item ])
      finished
  in
  wire_admission ~events_of (opened @ List.rev_append done_items [ terminal ])
;;

let test_responses_wire_withdraws_just_one_call () =
  let module B = Masc.Keeper_chat_agent_core_stream_bridge in
  let module E = Masc.Keeper_chat_events in
  let keeper, bridge, emitted, result, admission =
    responses_wire_admission ~completed:true [ "kept", finished_response_arguments ]
  in
  check bool "sibling requests execution" true (result.stop_reason = Agent_core.Types.StopToolUse);
  check bool "message reaches chat" true (B.terminal_message_had_text !bridge);
  check int "one admitted source" 1 admission.tool_source_map.source_tool_use_count;
  (match A.seal_turn keeper ~turn:0 ~tool_source_map:admission.tool_source_map with
   | Ok _ -> ()
   | Error detail -> fail detail);
  check (list tool_call) "only the finished call persists"
    [ { call_id = "kept"; call_name = "masc_keeper_delegate"
      ; args = finished_response_arguments; execution_id = None } ]
    (A.to_tool_calls keeper);
  let errors = List.filter_map
      (function E.Agent_core_stream_protocol_error error -> Some error | _ -> None)
      emitted
  in
  (match errors with
   | [ { E.kind = E.Tool_call_incomplete; tool_call_id = Some "cut"
       ; quarantined_occurrence = Some occurrence; _ } ] ->
     check int "current scope" (A.current_stream_scope keeper) occurrence.stream_scope;
     check int "quarantine follows the physical block" 0 occurrence.block_index
   | _ -> fail "expected one live diagnostic for the unfinished call");
  check (list string) "the completed sibling closes normally" [ "kept" ]
    (List.filter_map
       (function E.Tool_call_end { tool_call_id; _ } -> tool_call_id | _ -> None)
       emitted)
;;

let test_responses_wire_seals_in_output_order () =
  let first_args = {|{"prompt":"first"}|} and last_args = {|{"prompt":"last"}|} in
  let keeper, _, _, response, admission =
    responses_wire_admission ~completed:true
      [ "first", first_args; "unreadable", "{"; "last", last_args ]
  in
  (match response.unreadable_tool_uses with
   | [ { tool_use_id = "unreadable"; tool_use_ordinal = 1; _ } ] -> ()
   | _ -> fail "the unreadable sibling must keep its place between the admitted calls");
  let first_id, last_id =
    match admission.admitted with
    | [ Text "checking"; ToolUse { id = first; _ }; ToolUse { id = last; _ } ] -> first, last
    | _ -> fail "the completed response must admit the two readable siblings"
  in
  (match A.seal_turn keeper ~turn:0 ~tool_source_map:admission.tool_source_map with
   | Ok _ -> ()
   | Error detail -> fail detail);
  let approval planned_index tool_call_id =
    match A.planned_occurrence keeper ~turn:0 ~planned_index ~tool_call_id with
    | Error detail -> fail detail
    | Ok occurrence -> occurrence
  in
  let first_question = approval 0 first_id and last_question = approval 1 last_id in
  check bool "the unreadable sibling cannot borrow an admitted position" true
    (Result.is_error
       (A.planned_occurrence keeper ~turn:0 ~planned_index:1 ~tool_call_id:"unreadable"));
  let record planned_index tool_call_id block_index question =
    let execution_id = Ids.Execution_id.of_string ("exec-" ^ tool_call_id) in
    match A.record_execution_id keeper ~turn:0 ~planned_index ~tool_call_id ~execution_id with
    | Error detail -> fail detail
    | Ok occurrence ->
      check bool "the result joins the approval selected before either result" true
        (occurrence = question);
      check int "result joins the original live block" block_index occurrence.block_index;
      check int "result stays in the approved scope"
        (A.current_stream_scope keeper) occurrence.stream_scope;
      Some execution_id
  in
  let last = record 1 last_id 1 last_question in
  let first = record 0 first_id 3 first_question in
  let row call_id args execution_id : Masc.Keeper_chat_store.tool_call =
    { call_id; args; execution_id; call_name = "masc_keeper_delegate" }
  in
  check (list tool_call) "results stay on their own arguments in opening order"
    [ row "last" last_args last; row "unreadable" "{" None; row "first" first_args first ]
    (A.to_tool_calls keeper);
  List.iter (A.on_event keeper)
    [ message_start "next"
    ; start ~index:0 ~tool_id:(Some "first") ~tool_name:(Some "Read")
    ; message_stop_reason
    ; Agent_core.Types.MessageStop
    ];
  seal_turn ~turn:1 keeper [ 0 ]
;;

let test_responses_order_requires_exact_blocks () =
  let open Agent_core.Types in
  let call indices = Replay_item (Response_replay.Function_call, indices) in
  let reject groups =
    let keeper = A.create () in
    List.iter (A.on_event keeper)
      [ message_start "ambiguous"
      ; start ~index:0 ~tool_id:(Some "a") ~tool_name:(Some "Read")
      ; start ~index:1 ~tool_id:(Some "b") ~tool_name:(Some "Read")
      ];
    List.iter (fun items -> A.on_event keeper (ResponsesOutputItems items)) groups;
    List.iter (A.on_event keeper) [ message_stop_reason; MessageStop ];
    let tool_source_map : Agent_core.Hooks.admitted_tool_source_map =
      { source_tool_use_count = 2; admitted_tool_sources = [] }
    in
    match A.seal_turn keeper ~turn:0 ~tool_source_map with
    | Error _ -> ()
    | Ok _ -> fail "an invalid replay order sealed two real tool blocks"
  in
  reject [ [ call [ 0 ]; call [ 0 ] ] ];
  reject [ [ call [ 1 ] ] ];
  reject [ [ call [ 1 ]; call [ 2 ] ] ];
  reject [ [ call [ 1; 0 ] ] ];
  reject [ [ call [ 1 ]; call [ 0 ]; Replay_item (Response_replay.Reasoning, [ 1 ]) ] ];
  reject [ [ call [ 1 ]; call [ 0 ] ]; [ call [ 0 ]; call [ 1 ] ] ]
;;

let test_responses_wire_cut_response () =
  let module E = Masc.Keeper_chat_events in
  let keeper, _, emitted, result, admission =
    responses_wire_admission ~completed:false [ "kept", finished_response_arguments ]
  in
  check bool "whole response stop" true (result.stop_reason = Agent_core.Types.MaxTokens);
  check int "no admitted source" 0 admission.tool_source_map.source_tool_use_count;
  (match A.seal_turn keeper ~turn:0 ~tool_source_map:admission.tool_source_map with
   | Ok _ -> ()
   | Error detail -> fail detail);
  check (list tool_call) "no calls persist" [] (A.to_tool_calls keeper);
  let cut_ids =
    List.filter_map
      (function
        | E.Agent_core_stream_protocol_error { kind = E.Sse_stream_incomplete; tool_call_id; _ } ->
          tool_call_id
        | E.Agent_core_stream_protocol_error _ -> fail "unexpected per-item diagnostic"
        | _ -> None)
      emitted
  in
  check (list string) "the whole stream closes both calls" [ "cut"; "kept" ] cut_ids
;;

let test_openai_wire_stop_reasons_align_admission_and_seal () =
  let module E = Masc.Keeper_chat_events in
  List.iter
    (fun (finish_reason, expected_stop, expected_count, expected_quarantines, expected_ids) ->
       let label = "OpenAI " ^ finish_reason in
       let keeper, bridge, emitted, response, admission = openai_wire_stop_admission finish_reason in
       check bool (label ^ ": final stop") true (response.stop_reason = expected_stop);
       check int (label ^ ": actual admission inventory") expected_count
         admission.tool_source_map.source_tool_use_count;
       (match A.seal_turn keeper ~turn:0 ~tool_source_map:admission.tool_source_map with
        | Ok _ -> ()
        | Error detail -> fail (label ^ ": " ^ detail));
       check (list string) (label ^ ": durable calls") expected_ids
         (List.map (fun (call : Masc.Keeper_chat_store.tool_call) -> call.call_id)
            (A.to_tool_calls keeper));
       let quarantines =
         List.filter_map
           (function E.Agent_core_stream_protocol_error error -> Some error | _ -> None)
           emitted
       in
       check int (label ^ ": live bridge quarantines") expected_quarantines (List.length quarantines);
       check bool (label ^ ": text remains deliverable") true
         (Masc.Keeper_chat_agent_core_stream_bridge.terminal_message_had_text !bridge))
    [ "length", Agent_core.Llm_provider.Types.MaxTokens, 0, 1, []
    ; "stop", Agent_core.Llm_provider.Types.StopToolUse, 1, 0, [ "wire-call" ]
    ; "tool_calls", Agent_core.Llm_provider.Types.StopToolUse, 1, 0, [ "wire-call" ]
    ]
;;

let test_official_receipt_certifies_only_its_own_call () =
  let t = A.create () in
  start_runtime_attempt t;
  A.on_event t (message_start "official");
  let open_call index =
    A.on_event t (start ~index ~tool_id:(Some "reused") ~tool_name:(Some "Read"));
    A.on_event t (json_snapshot ~index {|{"file_path":"fixture.ml"}|})
  in
  open_call 1;
  let execution_id = Ids.Execution_id.of_string "exec-official-1" in
  (match A.record_official_execution_id t ~block_index:1 ~tool_call_id:"reused" ~execution_id with
   | Ok _ -> () | Error detail -> fail detail);
  A.on_event t (stop ~index:1);
  open_call 2;
  A.on_event t (stop ~index:2);
  check int "receipt does not seal or advance whole scope" 0 (A.current_stream_scope t);
  (match A.record_official_execution_id t ~block_index:2 ~tool_call_id:"reused" ~execution_id with
   | Error _ -> () | Ok _ -> fail "execution reused for sibling");
  A.on_event t message_stop_reason;
  A.on_event t Agent_core.Types.MessageStop;
  check int "outer failure keeps only committed sibling" 1
    (List.length (A.to_tool_calls_for_failure t));
  open_call 3;
  check int "late content after failed MessageStop cannot erase committed result" 1
    (List.length (A.to_tool_calls_for_failure t));
  start_runtime_attempt t;
  A.on_event t (message_start "fallback");
  open_call 1;
  (match A.record_official_execution_id t ~block_index:1 ~tool_call_id:"reused"
           ~execution_id:(Ids.Execution_id.of_string "exec-official-fallback") with
   | Ok _ -> () | Error detail -> fail detail);
  check int "fallback may reuse block and provider id without aliasing receipt" 2
    (List.length (A.to_tool_calls_for_failure t))
;;

type stream_end =
  | By_event of Agent_core.Types.sse_event
  | By_another_attempt
  | By_a_failed_turn

let stop_by stop_reason =
  Agent_core.Types.MessageDelta { stop_reason = Some stop_reason; usage = None }
;;

(* An official client runs its tools while its stream is open, so a call can
   have its result before anything ends the stream. [ran] has one and
   [waiting] has none. *)
let test_a_call_that_ran_keeps_its_row_whatever_ends_its_stream () =
  let module B = Masc.Keeper_chat_agent_core_stream_bridge in
  let module E = Masc.Keeper_chat_events in
  let execution_id = Ids.Execution_id.of_string "exec-ran" in
  let args = {|{"file_path":"fixture.ml"}|} in
  List.iter
    (fun (label, ending) ->
       let keeper = A.create () in
       start_runtime_attempt keeper;
       let bridge = ref (B.empty_state ()) in
       let removed = ref [] in
       let publish (translated : B.translated_event) =
         bridge := translated.bridge_state;
         List.iter
           (function
             | E.Agent_core_stream_protocol_error { quarantined_occurrence = Some occurrence; _ } ->
               removed := occurrence.block_index :: !removed
             | _ -> ())
           translated.chat_events
       in
       let feed event =
         A.on_event keeper event;
         publish
           (B.translate ~redact_text:Fun.id ~base_dir:(Filename.get_temp_dir_name ())
              ~stream_scope:(A.current_stream_scope keeper) !bridge event)
       in
       let open_call index tool_id =
         feed (start ~index ~tool_id:(Some tool_id) ~tool_name:(Some "Edit"));
         feed (json_snapshot ~index args)
       in
       feed (message_start "official");
       open_call 0 "ran";
       (match A.record_official_execution_id keeper ~block_index:0 ~tool_call_id:"ran" ~execution_id with
        | Ok occurrence -> bridge := B.record_tool_result !bridge occurrence
        | Error detail -> fail detail);
       feed (stop ~index:0);
       open_call 1 "waiting";
       feed (stop ~index:1);
       (match ending with
        | By_event event -> feed event
        | By_another_attempt ->
          let previous_scope = A.start_runtime_attempt keeper in
          publish (B.start_runtime_attempt ~previous_scope !bridge)
        | By_a_failed_turn -> ());
       publish (B.fail_stream !bridge ~reason:"turn failed");
       check (list tool_call) (label ^ ": saved rows")
         [ { call_id = "ran"; execution_id = Some execution_id; call_name = "Edit"; args } ]
         (A.to_tool_calls_for_failure keeper);
       check (list int) (label ^ ": blocks whose row leaves the live view") [ 1 ]
         (List.sort_uniq Int.compare !removed))
    [ "a pause", By_event (stop_by Agent_core.Types.PauseTurn)
    ; "the token limit", By_event (stop_by Agent_core.Types.MaxTokens)
    ; "a cut stream", By_event (Agent_core.Types.StreamIncomplete { reason = "closed" })
    ; ( "withdrawn Responses calls"
      , By_event (Agent_core.Types.ResponsesOutputItems
                    [ Incomplete_function_call 0; Incomplete_function_call 1 ]) )
    ; "a timeout", By_event (Agent_core.Types.Timeout "no event")
    ; ( "a conflict on the call itself"
      , By_event (start ~index:0 ~tool_id:(Some "other") ~tool_name:(Some "Read")) )
    ; "another attempt", By_another_attempt
    ; "a failed turn", By_a_failed_turn
    ]
;;

let test_a_paused_turn_that_succeeds_saves_the_calls_that_ran () =
  let t = A.create () in
  start_runtime_attempt t;
  A.on_event t (message_start "official");
  A.on_event t (start ~index:0 ~tool_id:(Some "ran") ~tool_name:(Some "Edit"));
  A.on_event t (json_snapshot ~index:0 "{}");
  let execution_id = Ids.Execution_id.of_string "exec-paused" in
  (match A.record_official_execution_id t ~block_index:0 ~tool_call_id:"ran" ~execution_id with
   | Ok _ -> () | Error detail -> fail detail);
  A.on_event t (stop ~index:0);
  A.on_event t (stop_by Agent_core.Types.PauseTurn);
  A.on_event t Agent_core.Types.MessageStop;
  (match A.close_turn_without_sources t ~turn:0 with
   | Ok () -> () | Error detail -> fail detail);
  check (list tool_call) "the finished turn saves the call"
    [ { call_id = "ran"; execution_id = Some execution_id; call_name = "Edit"; args = "{}" } ]
    (A.to_tool_calls t)
;;

let recovered_source_map registered_names calls =
  let tools = List.map (fun name ->
    Agent_core.Tool.create ~name ~description:"admission fixture" ~parameters:[]
      (fun _ -> Ok {Agent_core.Types.content="not executed"; content_blocks=None; _meta=None}))
    registered_names in
  let blocks = List.map (fun (id, name, input) ->
    Agent_core.Llm_provider.Types.ToolUse {id; name; input}) calls in
  let admission = Agent_core.Agent_tools.admit_tool_use_names
    ~stop_reason:Agent_core.Llm_provider.Types.StopToolUse ~unreadable_tool_uses:[]
    (Agent_core.Agent_tools.build_index tools) blocks in
  admission.tool_source_map
;;

let recovered_event ~stream_scope ~block_index ~provider_message_id
    ~tool_call_id ~provider_tool_name ~tool_call_name =
  let occurrence : Masc.Keeper_chat_events.tool_stream_occurrence =
    {stream_scope; block_index; provider_message_id} in
  Masc.Keeper_chat_events.Tool_call_admitted
    {occurrence; tool_call_id=Some tool_call_id; provider_tool_name; tool_call_name}
;;

let seal_admitted t ~turn ~tool_source_map =
  match A.seal_turn t ~turn ~tool_source_map with
  | Ok events -> events
  | Error detail -> fail detail
;;

(* The 11-05 shape: three calls stream, the middle one with arguments that are
   not one JSON object. Agent Core keeps it out of the response content but
   counts it at its place, so the keeper's stream inventory and the admission
   map agree and each admitted call binds its own block. *)
let test_unreadable_call_keeps_its_streamed_place_in_the_seal () =
  let t = A.create () in
  let events =
    [ message_start "unreadable-message"
    ; start ~index:0 ~tool_id:(Some "c0") ~tool_name:(Some "Read")
    ; json_snapshot ~index:0 "{}"
    ; stop ~index:0
    ; start ~index:1 ~tool_id:(Some "c1") ~tool_name:(Some "Read")
    ; json_snapshot ~index:1 {|{"path": "a""b"}|}
    ; stop ~index:1
    ; start ~index:2 ~tool_id:(Some "c2") ~tool_name:(Some "Read")
    ; json_snapshot ~index:2 "{}"
    ; stop ~index:2
    ; message_stop_reason
    ]
  in
  List.iter (A.on_event t) events;
  let module Acc = Agent_core.Llm_provider.Complete_stream_acc in
  let acc = Acc.create_stream_acc () in
  List.iter (Acc.accumulate_event acc) events;
  let response =
    match Acc.finalize_stream_acc acc with
    | Ok response -> response
    | Error _ -> fail "the stream must stand without the unreadable call"
  in
  let read_tool =
    Agent_core.Tool.create ~name:"Read" ~description:"admission fixture" ~parameters:[]
      (fun _ -> Ok {Agent_core.Types.content="not executed"; content_blocks=None; _meta=None})
  in
  let admission =
    Agent_core.Agent_tools.admit_tool_use_names
      ~stop_reason:response.stop_reason
      ~unreadable_tool_uses:response.unreadable_tool_uses
      (Agent_core.Agent_tools.build_index [ read_tool ])
      response.content
  in
  check int "inventory counts all three calls" 3
    admission.tool_source_map.source_tool_use_count;
  ignore (seal_admitted t ~turn:0 ~tool_source_map:admission.tool_source_map);
  let block_of ~planned_index ~tool_call_id =
    match
      A.record_execution_id t ~turn:0 ~planned_index ~tool_call_id
        ~execution_id:(Ids.Execution_id.of_string ("execution-" ^ tool_call_id))
    with
    | Ok occurrence -> occurrence.Masc.Keeper_chat_events.block_index
    | Error detail -> fail detail
  in
  check int "first admitted call binds block 0" 0 (block_of ~planned_index:0 ~tool_call_id:"c0");
  check int "second admitted call binds block 2" 2 (block_of ~planned_index:1 ~tool_call_id:"c2")
;;

let test_recovered_name_seals_exact_event_and_durable_row () =
  let t = A.create () in
  let raw_name = "Execute1139645993.1" in
  let input = `Assoc ["argv", `List [`String "printf"; `String "done"]] in
  let args = {|{"argv":["printf","done"]}|} in
  A.on_event t (message_start "recovered-message");
  A.on_event t (start ~index:3 ~tool_id:(Some "provider-recovered") ~tool_name:(Some raw_name));
  A.on_event t (json_snapshot ~index:3 args);
  A.on_event t (stop ~index:3);
  let tool_source_map = recovered_source_map ["Execute"]
    ["provider-recovered", raw_name, input] in
  let expected = [recovered_event ~stream_scope:0 ~block_index:3
    ~provider_message_id:(Some "recovered-message") ~tool_call_id:"provider-recovered"
    ~provider_tool_name:raw_name ~tool_call_name:"Execute"] in
  check bool "admission emits the original occurrence and raw name" true
    (seal_admitted t ~turn:0 ~tool_source_map = expected);
  check bool "repeated seal emits no second admission" true
    (seal_admitted t ~turn:0 ~tool_source_map = []);
  let execution_id = Ids.Execution_id.of_string "execution-recovered" in
  (match A.record_execution_id t ~turn:0 ~planned_index:0
      ~tool_call_id:"provider-recovered" ~execution_id with
   | Ok occurrence ->
     check bool "canonical result binds that same raw occurrence" true
       (occurrence = {Masc.Keeper_chat_events.stream_scope=0; block_index=3;
         provider_message_id=Some "recovered-message"})
   | Error detail -> fail detail);
  let calls = A.to_tool_calls t in
  check (list tool_call) "durable payload carries the admitted registered name"
    [{call_id="provider-recovered"; execution_id=Some execution_id;
      call_name="Execute"; args}] calls;
  let base_dir = Filename.temp_file "keeper-recovered-admission" "" in
  Sys.remove base_dir;
  Unix.mkdir base_dir 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let module Store = Masc.Keeper_chat_store in
    (match Store.append_tool_calls_result ~base_dir ~keeper_name:"recovered"
        ~tool_calls:calls () with
     | Ok () -> () | Error detail -> fail detail);
    let rows =
      match Store.load_all_result ~base_dir ~keeper_name:"recovered" with
      | Ok rows -> rows
      | Error error -> fail (Store.strict_decode_error_to_string error)
    in
    match rows with
    | [row] ->
      check bool "reloaded durable row is a tool call" true
        (Store.Role.equal row.role Store.Role.Tool);
      check (option string) "durable provider id stays verbatim"
        (Some "provider-recovered") row.tool_call_id;
      check (option string) "durable name is the registered spelling"
        (Some "Execute") row.tool_call_name;
      check bool "durable canonical execution survives reload" true
        (row.execution_id = Some execution_id);
      check string "durable arguments remain unchanged" args row.content
    | [] | _ :: _ :: _ -> fail "expected exactly one durable recovered call")
;;

let test_recovery_identity_mismatch_refuses_atomically () =
  List.iter (fun mismatch ->
    let t = A.create () in
    A.on_event t (message_start "atomic-recovery");
    List.iter (fun (index, id, name) ->
      A.on_event t (start ~index ~tool_id:(Some id) ~tool_name:(Some name));
      A.on_event t (json_snapshot ~index "{}");
      A.on_event t (stop ~index))
      [1, "raw-a", "Execute123.4"; 7, "raw-b", "Read567.8"];
    let valid = recovered_source_map ["Execute"; "Read"]
      ["raw-a", "Execute123.4", `Assoc []; "raw-b", "Read567.8", `Assoc []] in
    let invalid : Agent_core.Hooks.admitted_tool_source_map =
      {valid with admitted_tool_sources=List.mapi (fun index
          (source : Agent_core.Hooks.admitted_tool_use_source) ->
        if index = 0 then source else
          let name_resolution = match source.name_resolution with
            | Agent_core.Hooks.Registered_name -> fail "fixture was not recovered by admission"
            | Agent_core.Hooks.Recovered_name {tool_call_id; provider_name; registered_name} ->
              let tool_call_id, provider_name = match mismatch with
                | `Raw_id -> "different-provider-id", provider_name
                | `Raw_name -> tool_call_id, "Read999.9" in
              Agent_core.Hooks.Recovered_name {tool_call_id; provider_name; registered_name} in
          {source with name_resolution}) valid.admitted_tool_sources} in
    let before = A.to_tool_calls t in
    (match A.seal_turn t ~turn:0 ~tool_source_map:invalid with
     | Error _ -> () | Ok _ -> fail "mismatched original identity was admitted");
    check (list tool_call) "a later mismatch cannot partially rename an earlier source"
      before (A.to_tool_calls t);
    check bool "a refused seal cannot establish execution authority" false
      (A.current_scope_is_sealed t);
    (match A.record_execution_id t ~turn:0 ~planned_index:0 ~tool_call_id:"raw-a"
        ~execution_id:(Ids.Execution_id.of_string "premature-execution") with
     | Error _ -> () | Ok _ -> fail "failed seal left a usable source mapping");
    let events = seal_admitted t ~turn:0 ~tool_source_map:valid in
    check bool "the unchanged source can still seal with correct admission" true
      (events = [
        recovered_event ~stream_scope:0 ~block_index:1
          ~provider_message_id:(Some "atomic-recovery") ~tool_call_id:"raw-a"
          ~provider_tool_name:"Execute123.4" ~tool_call_name:"Execute";
        recovered_event ~stream_scope:0 ~block_index:7
          ~provider_message_id:(Some "atomic-recovery") ~tool_call_id:"raw-b"
          ~provider_tool_name:"Read567.8" ~tool_call_name:"Read"]))
    [`Raw_id; `Raw_name]
;;

let test_recovered_provider_id_reuse_stays_in_distinct_scopes () =
  let t = A.create () in
  List.iter (fun (turn, raw_name, registered_name, execution_name) ->
    A.on_event t (message_start "reused-message");
    A.on_event t (start ~index:2 ~tool_id:(Some "reused-id") ~tool_name:(Some raw_name));
    A.on_event t (json_snapshot ~index:2 "{}");
    A.on_event t (stop ~index:2);
    let tool_source_map = recovered_source_map [registered_name]
      ["reused-id", raw_name, `Assoc []] in
    check bool "reused provider identity emits only its own scoped correction" true
      (seal_admitted t ~turn ~tool_source_map = [
        recovered_event ~stream_scope:turn ~block_index:2
          ~provider_message_id:(Some "reused-message") ~tool_call_id:"reused-id"
          ~provider_tool_name:raw_name ~tool_call_name:registered_name]);
    match A.record_execution_id t ~turn ~planned_index:0 ~tool_call_id:"reused-id"
        ~execution_id:(Ids.Execution_id.of_string execution_name) with
    | Ok occurrence -> check int "result stays in its admitted scope" turn occurrence.stream_scope
    | Error detail -> fail detail)
    [0, "Execute123.4", "Execute", "execution-scope-a";
     1, "Read567.8", "Read", "execution-scope-b"];
  check (list tool_call) "same provider id retains both canonical names and executions"
    [{call_id="reused-id"; execution_id=Some (Ids.Execution_id.of_string "execution-scope-a");
      call_name="Execute"; args="{}"};
     {call_id="reused-id"; execution_id=Some (Ids.Execution_id.of_string "execution-scope-b");
      call_name="Read"; args="{}"}]
    (A.to_tool_calls t)
;;

(* A turn restored from the durable execution journal (#30728). The new
   process streamed nothing for it, so the journaled admission is the only
   authority that can seal it. The response holds the two calls admission kept;
   the provider made three, and the one at place 1 was refused. *)
let restored_response : Agent_core.Types.api_response =
  { id = "resp-restored"
  ; model = "model"
  ; unreadable_tool_uses = []
  ; stop_reason = Agent_core.Types.StopToolUse
  ; content =
      [ Agent_core.Llm_provider.Types.Text "running"
      ; Agent_core.Llm_provider.Types.ToolUse { id = "call-a"; name = "read"; input = `Assoc [ "path", `String "a" ] }
      ; Agent_core.Llm_provider.Types.ToolUse { id = "call-c"; name = "write"; input = `Assoc [] }
      ]
  ; usage = None
  ; telemetry = None
  }
;;

let restored_admission ?(ordinals = [ 0; 2 ]) ?(count = 3) () :
    Agent_core.Hooks.admitted_tool_source_map =
  { admitted_tool_sources =
      List.mapi
        (fun planned_index source_tool_use_ordinal ->
           { Agent_core.Hooks.planned_index
           ; source_tool_use_ordinal
           ; name_resolution = Agent_core.Hooks.Registered_name
           })
        ordinals
  ; source_tool_use_count = count
  }
;;

let restored_rows ?(a = None) ?(c = None) () : Masc.Keeper_chat_store.tool_call list =
  [ { call_id = "call-a"; execution_id = a; call_name = "read"; args = {|{"path":"a"}|} }
  ; { call_id = "call-c"; execution_id = c; call_name = "write"; args = "{}" }
  ]
;;

let seal_restored ?(turn = 3) ?(tool_source_map = restored_admission ()) t =
  A.seal_restored_turn t ~turn ~response:restored_response ~tool_source_map
;;

let test_restored_turn_seals_on_a_fresh_accumulator () =
  let t = A.create () in
  (match seal_restored t with
   | Ok () -> ()
   | Error detail -> fail detail);
  check bool "the restored scope is sealed" true (A.current_scope_is_sealed t);
  check (list tool_call) "each admitted call is a row" (restored_rows ()) (A.to_tool_calls t);
  let exec_a = Ids.Execution_id.of_string "exec-restored-a" in
  let exec_c = Ids.Execution_id.of_string "exec-restored-c" in
  (match
     A.record_execution_id t ~turn:3 ~planned_index:1 ~tool_call_id:"call-c"
       ~execution_id:exec_c
   with
   | Ok occurrence ->
     check int "the row sits at its provider call place" 2 occurrence.block_index
   | Error detail -> fail detail);
  (match
     A.record_execution_id t ~turn:3 ~planned_index:0 ~tool_call_id:"call-a"
       ~execution_id:exec_a
   with
   | Ok occurrence ->
     check int "the row sits at its provider call place" 0 occurrence.block_index
   | Error detail -> fail detail);
  check (list tool_call) "the executions join the restored rows"
    (restored_rows ~a:(Some exec_a) ~c:(Some exec_c) ()) (A.to_tool_calls t);
  (* The next provider call of the resumed run streams into a scope of its own. *)
  List.iter (A.on_event t)
    [ message_start "resp-next"
    ; start ~index:0 ~tool_id:(Some "call-next") ~tool_name:(Some "read")
    ; json_snapshot ~index:0 "{}"
    ; stop ~index:0
    ; message_stop_reason
    ];
  seal_turn ~turn:4 t [ 0 ];
  check int "the streamed turn adds one row" 3 (List.length (A.to_tool_calls t))
;;

let test_restored_turn_delivered_twice_has_no_new_effect () =
  let t = A.create () in
  let seal () =
    match seal_restored t with
    | Ok () -> ()
    | Error detail -> fail detail
  in
  seal ();
  seal ();
  check (list tool_call) "a second delivery adds no row" (restored_rows ()) (A.to_tool_calls t);
  (* A later runtime attempt moves the scope; the durable record still owns
     the turn, so the same delivery stays a no-op. *)
  start_runtime_attempt t;
  start_runtime_attempt t;
  seal ();
  check (list tool_call) "delivery after the scope moved adds no row" (restored_rows ())
    (A.to_tool_calls t);
  (match
     A.record_execution_id t ~turn:3 ~planned_index:0 ~tool_call_id:"call-a"
       ~execution_id:(Ids.Execution_id.of_string "exec-after-attempt")
   with
   | Ok occurrence -> check int "the restored scope still answers" 0 occurrence.stream_scope
   | Error detail -> fail detail);
  match seal_restored ~tool_source_map:(restored_admission ~ordinals:[ 0; 1 ] ()) t with
  | Ok () -> fail "a different admission for the restored turn must be refused"
  | Error _ -> ()
;;

let test_restored_turn_rejects_positions_outside_its_admission () =
  let refused name tool_source_map =
    let t = A.create () in
    match seal_restored t ~tool_source_map with
    | Ok () -> failf "%s must be refused" name
    | Error _ ->
      check (list tool_call) (name ^ " leaves no row") [] (A.to_tool_calls t)
  in
  refused "an ordinal at the call count" (restored_admission ~ordinals:[ 0; 3 ] ());
  refused "a negative ordinal" (restored_admission ~ordinals:[ -1; 2 ] ());
  refused "a repeated ordinal" (restored_admission ~ordinals:[ 2; 2 ] ());
  refused "fewer sources than admitted calls" (restored_admission ~ordinals:[ 0 ] ());
  refused "a negative count" (restored_admission ~count:(-1) ())
;;

let test_restored_turn_refuses_an_open_stream_scope () =
  let t = A.create () in
  List.iter (A.on_event t)
    [ message_start "resp-open"; start ~index:0 ~tool_id:(Some "call-open") ~tool_name:(Some "read") ];
  match seal_restored t with
  | Ok () -> fail "a restored turn must not share a scope with unsealed provider output"
  | Error _ -> ()
;;

let () =
  run "Keeper_stream_tool_accum"
    [ ( "accumulation"
      , [ test_case "fragments concatenate in order" `Quick test_fragments_concatenate_in_order
        ; test_case "snapshot replaces fragments" `Quick test_snapshot_replaces_fragments
        ; test_case "parallel blocks keep provider order" `Quick test_parallel_blocks_keep_provider_order
        ; test_case "duplicate start before payload is idempotent" `Quick
            test_duplicate_start_before_payload_is_idempotent
        ; test_case "duplicate start after payload is quarantined" `Quick
            test_duplicate_start_after_payload_is_quarantined
        ; test_case "replayed completed block is quarantined" `Quick
            test_replayed_completed_block_is_quarantined
        ; test_case "parallel duplicate ids remain delivery-only" `Quick
            test_parallel_blocks_with_same_call_id_stay_delivery_only
        ; test_case "tool call id stays opaque before persistence" `Quick
            test_tool_call_id_is_preserved_before_persistence
        ; test_case "replay identity compares raw provider values" `Quick
            test_replay_identity_is_compared_before_trimming
        ; test_case "tool occurrence retains message-start identity" `Quick
            test_tool_occurrence_keeps_the_start_message_identity
        ; test_case "conflicting start stays closed until new attempt" `Quick
            test_conflicting_start_cannot_reopen_until_stop
        ; test_case "block without tool name is dropped" `Quick
            test_block_without_tool_name_is_dropped
        ; test_case "MessageStop without reason is not tool authority" `Quick
            test_message_stop_without_reason_is_not_tool_authority
        ; test_case "stop before start cannot admit a later tool" `Quick
            test_stop_before_start_does_not_admit_later_tool
        ; test_case "non-tool events are ignored" `Quick test_non_tool_events_are_ignored
        ; test_case "identity-free non-tool start quarantines active tool" `Quick
            test_identity_free_non_tool_start_quarantines_active_tool
        ; test_case "malformed tool-use start invalidates active tool" `Quick
            test_malformed_tool_use_start_invalidates_active_tool
        ; test_case "valid start stays dropped until malformed stop" `Quick
            test_valid_start_after_malformed_tool_use_on_same_index_is_dropped
        ; test_case "invalid tool starts are ignored" `Quick test_invalid_tool_starts_are_ignored
        ; test_case "tool start on media-occupied index is dropped" `Quick
            test_tool_start_on_media_occupied_index_is_dropped
        ; test_case "media delta on active tool block quarantines the call" `Quick
            test_media_delta_on_active_tool_block_quarantines_the_call
        ; test_case "input delta after stop quarantines the call" `Quick
            test_input_delta_after_stop_quarantines_the_call
        ; test_case "producer and keeper reject ambiguous inputs together" `Quick
            test_producer_and_keeper_reject_ambiguous_tool_inputs_together
        ; test_case "non-executable stops preserve text and prior tools across continuation" `Quick
            test_non_executable_stop_reasons_keep_live_and_durable_tools_aligned
        ; test_case "unfinished Responses calls leave the sibling at source ordinal zero" `Quick
            test_unfinished_calls_keep_sibling_source_ordinal
        ; test_case "reconcilable stops retain executable tool blocks" `Quick
            test_reconcilable_stop_reasons_keep_tool_blocks
        ; test_case "OpenAI wire stops align admission and seal" `Quick
            test_openai_wire_stop_reasons_align_admission_and_seal
        ; test_case "a Responses item can stop while a sibling finishes" `Quick
            test_responses_wire_withdraws_just_one_call
        ; test_case "Responses binds out-of-order siblings to the original blocks" `Quick
            test_responses_wire_seals_in_output_order
        ; test_case "Responses rejects missing, repeated or conflicting source blocks" `Quick
            test_responses_order_requires_exact_blocks
        ; test_case "an incomplete Responses stream closes all remaining calls" `Quick
            test_responses_wire_cut_response
        ] )
    ; ( "execution identity"
      , [ test_case "recovered admission emits exact source and persists registered name" `Quick
            test_recovered_name_seals_exact_event_and_durable_row
        ; test_case "an unreadable call keeps its streamed place in the seal" `Quick
            test_unreadable_call_keeps_its_streamed_place_in_the_seal
        ; test_case "recovery identity mismatches refuse the whole seal" `Quick
            test_recovery_identity_mismatch_refuses_atomically
        ; test_case "recovered provider ids remain separate across scopes" `Quick
            test_recovered_provider_id_reuse_stays_in_distinct_scopes
        ; test_case "log commit attaches canonical id" `Quick
            test_log_commit_attaches_canonical_execution_identity
        ; test_case "unknown provider id is not positional" `Quick
            test_unknown_result_identity_is_not_attached_by_position
        ; test_case "parallel duplicate ids use planned occurrence" `Quick
            test_parallel_duplicate_ids_join_by_planned_occurrence
        ; test_case "later duplicate preserves an earlier join" `Quick
            test_later_duplicate_keeps_an_attached_identity
        ; test_case "canonical id cannot be overwritten" `Quick
            test_execution_identity_cannot_be_overwritten
        ; test_case "later turn may reuse provider id" `Quick
            test_provider_id_reuse_in_later_turn_keeps_both_executions
        ; test_case "providerless call is not execution authority" `Quick
            test_providerless_call_is_not_execution_authority
        ; test_case "blank provider message ids open new scopes" `Quick
            test_blank_provider_message_ids_open_distinct_scopes
        ; test_case "invalid tool start poisons provider scope" `Quick
            test_invalid_tool_start_poisons_the_provider_scope
        ; test_case "liveness timeout invalidates only the current scope" `Quick
            test_timeout_invalidates_only_the_current_scope
        ; test_case "open MessageStart replay keeps scope" `Quick
            test_open_message_start_replay_keeps_scope_and_fragments
        ; test_case "full message replay is quarantined" `Quick
            test_full_message_replay_is_quarantined
        ; test_case "blank message id replays unsealed scope" `Quick
            test_blank_message_id_replays_unsealed_scope
        ; test_case "blank message id cannot cross runtime attempts" `Quick
            test_blank_message_id_does_not_cross_runtime_attempts
        ; test_case "runtime attempt restarts turn coordinates" `Quick
            test_runtime_attempt_restarts_agent_core_turn_coordinates
        ; test_case "empty MessageStart opens shrink retry scope" `Quick
            test_empty_unsealed_message_start_opens_retry_scope
        ; test_case "scope advances across retry, seal and attempt" `Quick
            test_scope_advances_across_retry_seal_and_attempt
        ; test_case "MessageStart after progress remains invalid" `Quick
            test_message_start_after_stream_progress_remains_invalid
        ; test_case "a response opened again keeps its own rows" `Quick
            test_a_response_opened_again_keeps_its_own_rows
        ; test_case "committed MessageStart replay is quarantined" `Quick
            test_committed_message_replay_is_quarantined
        ; test_case "producer occurrence settles once" `Quick
            test_producer_occurrence_cannot_settle_twice
        ; test_case "unknown middle call keeps source ordinal" `Quick
            test_admission_source_ordinal_survives_unknown_middle_call
        ; test_case "pre-admission inventory is exact" `Quick
            test_pre_admission_tool_inventory_is_exact
        ; test_case "official receipt certifies only its own call" `Quick
            test_official_receipt_certifies_only_its_own_call
        ; test_case "a call that ran keeps its row whatever ends its stream" `Quick
            test_a_call_that_ran_keeps_its_row_whatever_ends_its_stream
        ; test_case "a paused turn that succeeds saves the calls that ran" `Quick
            test_a_paused_turn_that_succeeds_saves_the_calls_that_ran
        ; test_case "official turn without sources stays delivery-only" `Quick
            test_official_turn_without_sources_stays_delivery_only
        ; test_case "official close validates stream integrity" `Quick
            test_official_close_still_validates_stream_integrity
        ; test_case "canonical execution owns one stream occurrence" `Quick
            test_canonical_execution_cannot_own_two_stream_occurrences
        ; test_case "unfinalized tool block cannot seal" `Quick
            test_seal_rejects_unfinalized_tool_block
        ; test_case "failure drops finalized unsealed scope" `Quick
            test_failure_drops_finalized_unsealed_scope
        ; test_case "failure preserves sealed scope" `Quick
            test_failure_preserves_sealed_scope
        ; test_case "failure keeps only prior sealed scopes" `Quick
            test_failure_snapshot_keeps_only_prior_sealed_scopes
        ; test_case "fallback quarantines prior unsealed finalized scope" `Quick
            test_fallback_quarantines_prior_unsealed_finalized_scope
        ; test_case "runtime attempt transition uses seal authority" `Quick
            test_runtime_attempt_transition_uses_seal_authority
        ; test_case "failure preserves official closed scope" `Quick
            test_failure_preserves_official_closed_scope
        ] )
    ; ( "replay integrity"
      , [ test_case "closed tool start is quarantined" `Quick
            test_closed_tool_start_is_quarantined
        ] )
    ; ( "restored turn"
      , [ test_case "seals on a fresh accumulator" `Quick
            test_restored_turn_seals_on_a_fresh_accumulator
        ; test_case "a second delivery has no new effect" `Quick
            test_restored_turn_delivered_twice_has_no_new_effect
        ; test_case "positions outside the admission are refused" `Quick
            test_restored_turn_rejects_positions_outside_its_admission
        ; test_case "an open stream scope is refused" `Quick
            test_restored_turn_refuses_an_open_stream_scope
        ] )
    ]
