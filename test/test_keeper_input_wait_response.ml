open Alcotest
open Masc
module Response = Keeper_input_wait_response
module Store = Keeper_checkpoint_store
module Core = Agent_core

let pending ~run_id ~request_id =
  Core.Agent_input_request.
    { run_id; request =
        { request_id; participant_name = Some "operator"; question = "Original question?"
        ; schema = None; timeout_s = Some 1.0; created_at = 1.0 } }

let source_checkpoint pending =
  let tool = Core.Types.tool_schema_of_params
      ~name:"retained-tool" ~description:"Retained schema" ~parameters:[] () in
  let context = Core.Context.create_sync () in
  Core.Context.set context "retained-entry" (`Assoc ["nested", `String "original"]);
  Core.Checkpoint.
    { provider_binding = None; version = checkpoint_version; session_id = "trace-input-response"
    ; agent_name = "input-response"; model = "opaque-runtime"
    ; system_prompt = Some "Retained system"
    ; messages = [Core.Types.
        { origin = Llm_provider.Types.Conversation; role=User; content=[Text "Retained history"]; name=None; tool_call_id=None
        ;metadata=["origin", `String "original"]}]
    ; usage = Core.Types.empty_usage; turn_count = 4; created_at = 10.0
    ; tools = [tool]; tool_choice = Some Core.Types.Auto
    ; disable_parallel_tool_use = true; temperature = Some 0.5
    ; top_p = Some 0.8; top_k = Some 20; min_p = Some 0.1
    ; enable_thinking = Some true; preserve_thinking = Some true
    ; response_format = Core.Types.Off; reasoning_effort = None
    ; cache_system_prompt = true; context
    ; working_context = Some (`Assoc ["retained", `Bool true])
    ; pending_input = Some pending }

let exact (checkpoint : Core.Checkpoint.t) =
  let trace = match Keeper_id.Trace_id.of_string checkpoint.Core.Checkpoint.session_id with
    | Ok trace -> trace | Error detail -> fail detail in
  match Store.exact_snapshot_of_value ~expected_session_id:trace checkpoint with
  | Ok snapshot -> snapshot
  | Error error -> fail (Store.checkpoint_ref_load_error_to_string error)

let prepare env source supplied response =
  Response.prepare ~net:env#net ~source
    ~expected_source_ref:(Store.exact_snapshot_reference source)
    ~pending:supplied ~response

let prepared = function Ok value -> value | Error _ -> fail "response candidate refused"

let test_canonical_response_preserves_complete_checkpoint () =
  Eio_main.run @@ fun env ->
  let owned = pending ~run_id:"run-a" ~request_id:"request-a" in
  let source = exact (source_checkpoint owned) in
  let original = Store.exact_snapshot_checkpoint source in
  let before = Core.Checkpoint.to_string original in
  let forged = {owned with request={owned.request with question="Forged question"}} in
  List.iter (fun response ->
    let candidate = prepare env source forged response |> prepared in
    let after = Response.checkpoint candidate in
    check bool "candidate consumes only its original wait" true (after.pending_input=None);
    (* The source's proof finds its messages in the candidate by identity: an
       equal copy of one would have the whole history encoded again. *)
    check bool "the candidate holds the very messages of its source" true
      (List.for_all2 (==) original.messages
         (List.take (List.length original.messages) after.messages));
    let restored = {after with messages=original.messages; pending_input=original.pending_input} in
    check string "all other checkpoint fields are preserved" before
      (Core.Checkpoint.to_string restored);
    check string "original snapshot was not changed" before (Core.Checkpoint.to_string original);
    check bool "candidate retains the exact source witness" true
      (Keeper_checkpoint_ref.equal (Response.source_ref candidate)
         (Store.exact_snapshot_reference source));
    (match response with
     | Core.Hooks.Answer _ ->
       check bool "answer uses the canonical question" true
         (after.messages = original.messages @ [Core.Types.
           { origin = Llm_provider.Types.Conversation; role=User; content=[Text "[User input] Original question?: \"yes\""]
           ;name=None;tool_call_id=None;metadata=[]}])
     | Core.Hooks.Declined ->
       check bool "explicit decline preserves history and reports canonical question" true
         (after.messages = original.messages @ [Core.Types.user_msg "[Input declined] Original question?"])
     | Core.Hooks.Timeout ->
       check bool "explicit timeout is distinct and preserves original history" true
         (after.messages = original.messages @ [{ (Core.Types.user_msg "[Input timed out] Original question?") with origin=Core.Types.Recovery_instruction }]));
    match prepare env (exact after) owned response with
    | Error (Response.Input_not_current Core.Agent_input_request.No_pending_request) -> ()
    | Error (Source_changed _ | Input_checkpoint_failed _ | Resume_refused _ | Input_not_current Request_not_current)
    | Ok _ -> fail "duplicate response was accepted")
    [Core.Hooks.Answer (`String "yes"); Core.Hooks.Declined; Core.Hooks.Timeout]

let test_stale_run_request_and_source_are_refused () =
  Eio_main.run @@ fun env ->
  let owned = pending ~run_id:"run-a" ~request_id:"request-a" in
  let source = exact (source_checkpoint owned) in
  List.iter (fun supplied ->
    match prepare env source supplied Core.Hooks.Declined with
    | Error (Response.Input_not_current Core.Agent_input_request.Request_not_current) -> ()
    | Error (Source_changed _ | Input_checkpoint_failed _ | Resume_refused _ | Input_not_current No_pending_request)
    | Ok _ -> fail "a different run or request was accepted")
    [ {owned with run_id="run-b"}
    ; {owned with request={owned.request with request_id="request-b"}} ];
  let changed = exact {(Store.exact_snapshot_checkpoint source) with
    pending_input=Some (pending ~run_id:"run-b" ~request_id:"request-b")} in
  match Response.prepare ~net:env#net ~source:changed
      ~expected_source_ref:(Store.exact_snapshot_reference source)
      ~pending:owned ~response:Core.Hooks.Declined with
  | Error (Response.Source_changed actual) ->
    check bool "same-turn replacement returns the actual exact source" true
      (Keeper_checkpoint_ref.equal actual (Store.exact_snapshot_reference changed))
  | Error (Input_not_current _ | Input_checkpoint_failed _ | Resume_refused _) | Ok _ ->
    fail "same-turn source replacement was not refused"

let test_autonomous_input_owner_rejects_lost_response_lineage () =
  let root = Filename.temp_dir "autonomous-input-owner-" "" in
  Fun.protect ~finally:(fun () -> Eio_main.run (fun env ->
    Eio.Path.rmtree ~missing_ok:true Eio.Path.(env#fs / root))) @@ fun () ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  Server_startup_state.mark_state_ready ();
  let workspace = Workspace.default_config root in
  ignore (Workspace.init workspace ~agent_name:(Some "autonomous-input-test"));
  let original = source_checkpoint (pending ~run_id:"run-a" ~request_id:"request-a") in
  let keeper_name = original.agent_name in
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc [
    "name",`String keeper_name;"trace_id",`String original.session_id;
    "activation_mode",`String "manual"]) |> prepared in
  Keeper_meta_store.replace_snapshot workspace meta |> prepared;
  Keeper_owner_registry.install_from_store ~sw ~operation_runner:None
    workspace |> prepared |> ignore;
  let owner = Keeper_owner_registry.get ~base_path:root ~keeper_name |> prepared in
  let session_dir = Filename.concat root original.session_id in
  Unix.mkdir session_dir 0o700;
  let accepted = ref None in
  let prepare source = Keeper_input_checkpoint_producer.prepare ~base_path:root ~keeper_name
      ~session_dir ~trace_id:meta.runtime.trace_id
      ~source:(Option.map (fun checkpoint -> Keeper_turn_history.Full checkpoint) source) in
  let refused_source label source = match prepare source with
    | Error (Keeper_input_checkpoint_producer.Source_changed | Source_missing) -> ()
    | Error _ | Ok _ -> fail label in
  (match Keeper_owner.run_autonomous_turn owner (fun () ->
     let producer = prepare None |> prepared in
     let producer = Keeper_input_checkpoint_producer.publish_autonomous producer (Keeper_turn_history.Full original) |> prepared in
     let candidate = Response.prepare ~net:env#net ~source:(exact original)
         ~expected_source_ref:(Store.exact_snapshot_reference (exact original))
         ~pending:(Option.get original.pending_input) ~response:(Core.Hooks.Answer (`String "production")) |> prepared in
     let consumed = Response.checkpoint candidate in
     ignore (Keeper_input_checkpoint_producer.publish_autonomous producer (Keeper_turn_history.Full consumed) |> prepared);
     accepted := Some consumed;
     refused_source "old wait was resurrected" (Some original);
     refused_source "missing source borrowed consumed evidence" None;
     refused_source "pending=None hid the missing accepted answer"
       (Some {original with pending_input=None});
     let progressed = {consumed with messages=consumed.messages @ [Core.Types.
       { origin = Llm_provider.Types.Conversation; role=Assistant;content=[Text "answer retained"];name=None;tool_call_id=None;metadata=[]}]} in
     ignore (prepare (Some progressed) |> prepared)) with
   | Ok (`Ran ()) -> ()
   | Ok (`Busy _ | `Interrupted) | Error _ -> fail "autonomous publication did not run");
  let reference = Keeper_owner.input_checkpoint owner ~trace_id:meta.runtime.trace_id |> prepared
    |> (function Keeper_chat_operation_store.Input_observed reference -> reference
      | Input_unobserved | Prior_input_unavailable -> fail "input owner was not observed") in
  let observed = Store.load_retained_exact_snapshot ~session_dir ~reference |> prepared
    |> Store.exact_snapshot_checkpoint in
  check bool "consumed payload remains authoritative after child settlement" true
    (observed.pending_input=None && observed.messages=(Option.get !accepted).messages);
  ignore (Keeper_owner.begin_stopping owner |> prepared)

(* A turn that holds the end of its history answers for the retained input as
   one that holds all of it: by the stored chain, else by the messages, with
   those before the tail read back. *)
let test_a_tail_answers_as_its_whole_history () =
  let root = Filename.temp_dir "tail-input-owner-" "" in
  Fun.protect ~finally:(fun () -> Eio_main.run (fun env ->
    Eio.Path.rmtree ~missing_ok:true Eio.Path.(env#fs / root))) @@ fun () ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  Server_startup_state.mark_state_ready ();
  let workspace = Workspace.default_config root in
  ignore (Workspace.init workspace ~agent_name:(Some "tail-input-test"));
  let original = source_checkpoint (pending ~run_id:"run-a" ~request_id:"request-a") in
  let keeper_name = original.agent_name in
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc [
    "name", `String keeper_name; "trace_id", `String original.session_id;
    "activation_mode", `String "manual"]) |> prepared in
  Keeper_meta_store.replace_snapshot workspace meta |> prepared;
  Keeper_owner_registry.install_from_store ~sw ~operation_runner:None
    workspace |> prepared |> ignore;
  let owner = Keeper_owner_registry.get ~base_path:root ~keeper_name |> prepared in
  let session_dir = Filename.concat root original.session_id in
  Unix.mkdir session_dir 0o700;
  let text_msg role body : Core.Types.message =
    { origin = Llm_provider.Types.Conversation
    ; role; content = [Core.Types.Text body]
    ; name = None; tool_call_id = None; metadata = [] } in
  let prepare_history source =
    Keeper_input_checkpoint_producer.prepare ~base_path:root ~keeper_name
      ~session_dir ~trace_id:meta.runtime.trace_id ~source in
  let save_closed ckpt =
    match Store.save_agent_core_for_keeper ~keeper_name ~session_dir
        ~history_retained:4 ~boundary:Core.Checkpoint_objects.Turn_closes ckpt with
    | Ok (Store.Saved { checkpoint; _ }) -> checkpoint
    | Ok (Store.Stale_noop _) -> fail "unexpected stale checkpoint save"
    | Error detail -> fail detail in
  let load_tail ~from =
    match Store.load_agent_core_tail_for_save ~keeper_name ~session_dir
        ~session_id:original.session_id ~from with
    | Ok tail -> tail
    | Error error -> fail (Store.checkpoint_load_error_to_string error) in
  (match Keeper_owner.run_autonomous_turn owner (fun () ->
     let producer = prepare_history None |> prepared in
     let producer = Keeper_input_checkpoint_producer.publish_autonomous producer
       (Keeper_turn_history.Full original) |> prepared in
     let candidate = Response.prepare ~net:env#net ~source:(exact original)
         ~expected_source_ref:(Store.exact_snapshot_reference (exact original))
         ~pending:(Option.get original.pending_input)
         ~response:(Core.Hooks.Answer (`String "production")) |> prepared in
     let consumed = Response.checkpoint candidate in
     ignore (Keeper_input_checkpoint_producer.publish_autonomous producer
       (Keeper_turn_history.Full consumed) |> prepared);
     let turn_1_reply = text_msg Core.Types.Assistant "turn 1 reply" in
     let turn_2_msgs =
       [ text_msg Core.Types.User "turn 2 question"
       ; text_msg Core.Types.Assistant "turn 2 reply" ] in
     let turn_3_msg = text_msg Core.Types.User "turn 3 follow-up" in
     let turn_1 = save_closed
       { consumed with turn_count = 5; messages = consumed.messages @ [turn_1_reply] } in
     let turn_2 = save_closed
       { turn_1 with turn_count = 6; messages = turn_1.messages @ turn_2_msgs } in
     let matching_tail = load_tail ~from:3 in
     let matching_ckpt = Keeper_turn_history.checkpoint (Keeper_turn_history.Tail matching_tail) in
     check int "matching tail starts at closed turn 1 boundary" 3
       (Keeper_turn_history.first_message (Keeper_turn_history.Tail matching_tail));
     check int "matching tail holds only turn 2 messages" 2 (List.length matching_ckpt.messages);
     (* 1. Matching stored chain succeeds on Tail just like Full, including after appending open messages. *)
     ignore (prepare_history (Some (Keeper_turn_history.Full turn_2)) |> prepared);
     ignore (prepare_history (Some (Keeper_turn_history.Tail matching_tail)) |> prepared);
     let progressed_full =
       { turn_2 with turn_count = 7; messages = turn_2.messages @ [turn_3_msg] } in
     let progressed_tail =
       Store.tail_with_checkpoint matching_tail
         { matching_ckpt with turn_count = 7; messages = matching_ckpt.messages @ [turn_3_msg] } in
     ignore (prepare_history (Some (Keeper_turn_history.Full progressed_full)) |> prepared);
     ignore (prepare_history (Some (Keeper_turn_history.Tail progressed_tail)) |> prepared);
     (* Mismatched pending_input on a Tail still fails with Source_changed before prefix lookup. *)
     let wrong_pending_tail =
       Store.tail_with_checkpoint matching_tail
         { matching_ckpt with pending_input = original.pending_input } in
     (match prepare_history (Some (Keeper_turn_history.Tail wrong_pending_tail)) with
      | Error Keeper_input_checkpoint_producer.Source_changed -> ()
      | Error error ->
        fail ("expected Source_changed for pending_input mismatch, got: "
              ^ Keeper_input_checkpoint_producer.error_to_string error)
      | Ok _ -> fail "expected pending_input mismatch on tail to fail");
     (* The stored chain shows nothing for a tail whose messages were changed
        after the read, so the messages before it are read back and compared. *)
     let rewritten_tail =
       Store.tail_with_checkpoint matching_tail { matching_ckpt with messages = [turn_3_msg] } in
     ignore (prepare_history (Some (Keeper_turn_history.Tail rewritten_tail)) |> prepared);
     (* Another history was saved in its place: the whole and the tail of it
        are refused alike. *)
     let diverged_1 = save_closed
       { consumed with turn_count = 7
       ; messages =
           [ text_msg Core.Types.User "different retained history"
           ; text_msg Core.Types.User "different answer"
           ; turn_1_reply ] } in
     let diverged_2 = save_closed
       { diverged_1 with turn_count = 8; messages = diverged_1.messages @ turn_2_msgs } in
     let diverged_tail = load_tail ~from:3 in
     check int "diverged tail starts at closed turn 1 boundary" 3
       (Keeper_turn_history.first_message (Keeper_turn_history.Tail diverged_tail));
     (match prepare_history (Some (Keeper_turn_history.Full diverged_2)) with
      | Error Keeper_input_checkpoint_producer.Source_changed -> ()
      | Error error ->
        fail ("expected Source_changed for diverged Full history, got: "
              ^ Keeper_input_checkpoint_producer.error_to_string error)
      | Ok _ -> fail "expected diverged Full history to fail");
     (match prepare_history (Some (Keeper_turn_history.Tail diverged_tail)) with
      | Error Keeper_input_checkpoint_producer.Source_changed -> ()
      | Error error ->
        fail ("expected Source_changed for diverged tail, got: "
              ^ Keeper_input_checkpoint_producer.error_to_string error)
      | Ok _ -> fail "expected diverged tail to fail");
     (* The tail read before that no longer has its earlier messages on disk. *)
     (match prepare_history (Some (Keeper_turn_history.Tail rewritten_tail)) with
      | Error (Keeper_input_checkpoint_producer.Earlier_history_unread Store.Base_moved) -> ()
      | Error error ->
        fail ("expected Earlier_history_unread Base_moved, got: "
              ^ Keeper_input_checkpoint_producer.error_to_string error)
      | Ok _ -> fail "expected a tail of a replaced history to fail");
     (* A history shorter than the retained input. *)
     ignore (save_closed { consumed with turn_count = 9; messages = original.messages });
     let short_tail = load_tail ~from:0 in
     check int "short tail starts at message 0" 0
       (Keeper_turn_history.first_message (Keeper_turn_history.Tail short_tail));
     (match prepare_history (Some (Keeper_turn_history.Tail short_tail)) with
      | Error Keeper_input_checkpoint_producer.Source_changed -> ()
      | Error error ->
        fail ("expected Source_changed for short tail, got: "
              ^ Keeper_input_checkpoint_producer.error_to_string error)
      | Ok _ -> fail "expected short tail to fail");
     (* With the stored messages gone, neither the chain nor the retained
        messages can be read. *)
     Fs_compat.remove_tree (Filename.concat session_dir Keeper_checkpoint_object_store.dirname);
     (match prepare_history (Some (Keeper_turn_history.Tail matching_tail)) with
      | Error (Keeper_input_checkpoint_producer.Source_read_failed (Store.Source_unavailable _)) -> ()
      | Error error ->
        fail ("expected Source_read_failed, got: "
              ^ Keeper_input_checkpoint_producer.error_to_string error)
      | Ok _ -> fail "expected a tail with no stored messages to fail")) with
   | Ok (`Ran ()) -> ()
   | Ok (`Busy _ | `Interrupted) | Error _ -> fail "tail producer check did not run");
  ignore (Keeper_owner.begin_stopping owner |> prepared)

let test_superseded_retained_input_checkpoint_recovers_on_next_turn () =
  let root = Filename.temp_dir "superseded-input-owner-" "" in
  Fun.protect ~finally:(fun () -> Eio_main.run (fun env ->
    Eio.Path.rmtree ~missing_ok:true Eio.Path.(env#fs / root))) @@ fun () ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  Server_startup_state.mark_state_ready ();
  let workspace = Workspace.default_config root in
  ignore (Workspace.init workspace ~agent_name:(Some "superseded-input-test"));
  let base_cp =
    { (source_checkpoint (pending ~run_id:"run-a" ~request_id:"request-a")) with
      pending_input = None
    ; turn_count = 15
    }
  in
  let keeper_name = base_cp.agent_name in
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc [
    "name",`String keeper_name;"trace_id",`String base_cp.session_id;
    "activation_mode",`String "manual"]) |> prepared in
  Keeper_meta_store.replace_snapshot workspace meta |> prepared;
  Keeper_owner_registry.install_from_store ~sw ~operation_runner:None
    workspace |> prepared |> ignore;
  let owner = Keeper_owner_registry.get ~base_path:root ~keeper_name |> prepared in
  let session_dir = Keeper_types_support.keeper_session_dir workspace base_cp.session_id in
  let accepted_dir = Filename.concat session_dir "accepted-checkpoints" in
  Fs_compat.mkdir_p accepted_dir;
  let v13_bytes =
    match Core.Checkpoint.to_json base_cp with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (k, v) -> if String.equal k "version" then (k, `Int 13) else (k, v))
           fields)
      |> Yojson.Safe.to_string
    | _ -> fail "expected checkpoint JSON object"
  in
  let v13_sha = Agent_core_sha256.digest_string v13_bytes in
  let v13_ref =
    Keeper_checkpoint_ref.of_persisted
      ~trace_id:meta.runtime.trace_id
      ~turn_count:15
      ~sha256:v13_sha
    |> prepared
  in
  Fs_compat.save_file_atomic
    (Filename.concat accepted_dir (Agent_core_sha256.to_hex v13_sha ^ ".json")) v13_bytes
  |> prepared;
  (match Store.load_retained_snapshot ~session_dir ~reference:v13_ref with
   | Ok (Store.Retained_superseded { expected_version; got_version; pending_input = None; _ }) ->
     check int "expected current checkpoint version" Core.Checkpoint.checkpoint_version expected_version;
     check int "expected superseded got_version 13" 13 got_version
   | Ok (Store.Retained_superseded { pending_input = Some _; _ })
   | Ok (Store.Retained_current _)
   | Error _ ->
     fail "expected Retained_superseded with pending_input = None");
  let fresh_turn_1 = { base_cp with turn_count = 1 } in
  (match Keeper_owner.run_autonomous_turn owner (fun () ->
     let writer =
       Keeper_owner.begin_input_checkpoint owner ~trace_id:meta.runtime.trace_id
       |> prepared
     in
     ignore
       (Keeper_owner.advance_autonomous_input_checkpoint
          owner
          ~writer
          ~checkpoint:v13_ref
        |> prepared);
     (match Keeper_input_wait_observation.read ~base_path:root ~keeper_name ~expected_trace:meta.runtime.trace_id with
      | Ok (Keeper_input_wait_observation.Consumed r) ->
        check bool "observation reads superseded consumed ref" true (Keeper_checkpoint_ref.equal r v13_ref)
      | Ok (Keeper_input_wait_observation.Unobserved _ | Keeper_input_wait_observation.Pending _)
      | Error _ -> fail "superseded retained checkpoint failed observation");
     let producer =
       Keeper_input_checkpoint_producer.prepare
         ~base_path:root
         ~keeper_name
         ~session_dir
         ~trace_id:meta.runtime.trace_id
         ~source:None
       |> prepared
     in
     ignore (Keeper_input_checkpoint_producer.publish_autonomous producer (Keeper_turn_history.Full fresh_turn_1) |> prepared)) with
   | Ok (`Ran ()) -> ()
   | Ok (`Busy _ | `Interrupted) | Error _ -> fail "superseded recovery did not run");
  let reference = Keeper_owner.input_checkpoint owner ~trace_id:meta.runtime.trace_id |> prepared
    |> (function Keeper_chat_operation_store.Input_observed reference -> reference
      | Input_unobserved | Prior_input_unavailable -> fail "input owner was not observed") in
  check int "fresh turn count replaced superseded predecessor" 1 reference.turn_count;
  ignore (Keeper_owner.begin_stopping owner |> prepared)

let test_install_refuses_stale_nonhistory () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs env#fs;
  let root=Filename.temp_dir "input-response-stale-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
  let owned=pending ~run_id:"original-run" ~request_id:"original-request" in
  let checkpoint=source_checkpoint owned in
  let operation_id=Keeper_chat_operation.Operation_id.of_string "original-response-operation" |> Result.get_ok in
  let scope=Keeper_execution_scope_id.direct_operation operation_id in
  let frame=Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
      (Keeper_repetition_snapshot.Fresh scope) |> Result.get_ok in
  Keeper_repetition_context.save checkpoint.context frame;
  let retained=exact checkpoint in
  let reference=Store.exact_snapshot_reference retained in
  let waiting=Keeper_semantic_execution.input_wait ~checkpoint:reference ~pending:owned |> Result.get_ok in
  let authority=Response.authorize ~session_root:root ~operation_id ~waiting ~destination:Keeper_semantic_execution.Canonical_input ~recorded:None in
  let session_dir=Filename.concat root checkpoint.session_id in
  Fs_compat.mkdir_p session_dir;
  ignore (Store.retain_exact_snapshot ~session_dir retained |> Store.require_confirmed_installation |> Result.get_ok);
  let candidates =
    [ (let context=Core.Context.copy checkpoint.context in
       Core.Context.delete context "retained-entry"; {checkpoint with context})
    ; {checkpoint with working_context=None}
    ; {checkpoint with tools=[]}
    ; {checkpoint with turn_count=checkpoint.turn_count+1} ] in
  List.iter (fun stale ->
    let canonical=Store.agent_core_checkpoint_path ~session_dir ~session_id:checkpoint.session_id in
    ignore (Masc_test_deps.write_checkpoint_head ~session_dir ~path:canonical stale : string);
    let before=Fs_compat.load_file canonical in
    (match Response.prepare_installation ~net:env#net ~authority ~response:Core.Hooks.Declined with
     | Error (Response.Invalid_response _) -> ()
     | Error _ | Ok _ -> fail "stale nonhistory was accepted or misclassified");
    check string "refused response does not overwrite canonical evidence" before (Fs_compat.load_file canonical);
    let after=Store.load_retained_exact_snapshot ~session_dir ~reference |> Result.get_ok in
    check bool "refused response preserves the exact original retained checkpoint" true
      (Keeper_checkpoint_ref.equal (Store.exact_snapshot_reference retained)
         (Store.exact_snapshot_reference after))) candidates;
  let context=Core.Context.copy checkpoint.context in
  Core.Context.set_session context "message_count" (`Int (List.length checkpoint.messages));
  let canonical={checkpoint with Core.Checkpoint.context} in
  let path=Store.agent_core_checkpoint_path ~session_dir ~session_id:checkpoint.session_id in
  ignore (Masc_test_deps.write_checkpoint_head ~session_dir ~path canonical : string);
  (* Unsorted nested objects must derive the same exact C after the response
     intent is supplied to fresh authority with a different answer key order. *)
  let answer=Core.Hooks.Answer (`Assoc ["z",`Float (-0.);"a",`Assoc ["n",`Int 1;"b",`String "yes"]]) in
  let replay_answer=Core.Hooks.Answer (`Assoc ["a",`Assoc ["b",`String "yes";"n",`Int 1];"z",`Float (-0.)]) in
  let plan=match Response.prepare_installation ~net:env#net ~authority ~response:answer with
    | Ok plan -> plan | Error error -> fail (Response.installation_error_to_string error) in
  let intent=Response.planned_intent plan in
  check bool "preparation leaves canonical source unchanged" true
    (Keeper_checkpoint_ref.equal intent.source
      (Store.exact_snapshot_reference (Store.load_agent_core_exact_snapshot ~session_dir ~session_id:checkpoint.session_id |> Result.get_ok)));
  check bool "canonical source may differ from original W" false (Keeper_checkpoint_ref.equal intent.source waiting.checkpoint);
  List.iter (fun reference -> ignore (Store.load_retained_exact_snapshot ~session_dir ~reference |> Result.get_ok))
    [intent.source;intent.candidate];
  (* This physical-only fixture exercises the primitive. Actual intent journaling
     and fresh Owner recovery are exercised through HTTP/SQLite below. *)
  let receipt=match Response.install plan with
    | Ok receipt -> receipt | Error error -> fail (Response.installation_error_to_string error) in
  check bool "physical receipt stays bound to original authority" true (Response.belongs_to receipt authority);
  let consumed=Store.load_retained_exact_snapshot ~session_dir ~reference:(Response.installed_checkpoint receipt)
    |> Result.get_ok |> Store.exact_snapshot_checkpoint in
  check bool "physical Answer consumes original pending" true (consumed.pending_input=None);
  check int "physical Answer adds only canonical response" 2 (List.length consumed.messages);
  check bool "consumed derived count agrees with new history" true
    (Core.Context.get_session consumed.context "message_count"=Some (`Int 2));
  check bool "physical Answer keeps original working context and tools" true
    (consumed.working_context=checkpoint.working_context && consumed.tools=checkpoint.tools);
  let fresh=Response.authorize ~session_root:root ~operation_id ~waiting ~destination:Keeper_semantic_execution.Canonical_input ~recorded:(Some intent) in
  check bool "old receipt cannot become fresh authority" false (Response.belongs_to receipt fresh);
  (match Response.prepare_installation ~net:env#net ~authority:fresh ~response:Core.Hooks.Timeout with
   | Error (Response.Invalid_response _) -> () | Error _ | Ok _ -> fail "recovery changed recorded response");
  let conflicting = Core.Hooks.Answer (`Assoc
    ["a",`Assoc ["b",`String "yes";"n",`Int 1];"z",`Float 0.]) in
  (match Response.prepare_installation ~net:env#net ~authority:fresh ~response:conflicting with
   | Error (Response.Invalid_response _) -> ()
   | Error _ | Ok _ -> fail "a different serialized answer reused the previous candidate");
  let candidate_path=Filename.concat (Filename.concat session_dir Store.retained_dirname)
    (Agent_core_sha256.to_hex intent.candidate.sha256 ^ ".json") in
  let candidate_bytes=Fs_compat.load_file candidate_path in
  Fs_compat.save_file candidate_path "corrupt retained candidate";
  Fun.protect ~finally:(fun () -> Fs_compat.save_file candidate_path candidate_bytes) (fun () ->
    match Response.prepare_installation ~net:env#net ~authority:fresh ~response:replay_answer with
    | Error (Response.Retained_unavailable _) -> () | Error _ | Ok _ -> fail "corrupt recorded C was replaced from source");
  let recovered=Response.prepare_installation ~net:env#net ~authority:fresh ~response:replay_answer
    |> function Ok plan -> plan | Error error -> fail (Response.installation_error_to_string error) in
  let canonical_before=Store.load_agent_core_exact_snapshot ~session_dir ~session_id:checkpoint.session_id |> Result.get_ok in
  let changed={consumed with working_context=Some (`Assoc ["other",`Bool true])} in
  ignore (Masc_test_deps.write_checkpoint_head ~session_dir ~path changed : string);
  (match Response.install recovered with
   | Error (Response.Installation_unconfirmed _) -> () | Error _ | Ok _ -> fail "captured C CAS overwrote foreign canonical");
  ignore
    (Masc_test_deps.write_checkpoint_head ~session_dir ~path
       (Store.exact_snapshot_checkpoint canonical_before) : string);
  let recovered=Response.prepare_installation ~net:env#net ~authority:fresh ~response:replay_answer
    |> function Ok plan -> plan | Error error -> fail (Response.installation_error_to_string error) in
  let receipt=Response.install recovered |> function Ok receipt -> receipt | Error error -> fail (Response.installation_error_to_string error) in
  check bool "fresh confirmed rewrite belongs only to fresh authority" true (Response.belongs_to receipt fresh);
  check bool "recovery installs the exact recorded candidate" true (Keeper_checkpoint_ref.equal intent.candidate (Response.installed_checkpoint receipt))

(* Actual physical files, SQLite and an independently executing Owner child
   publishing G through the real Producer. This does not dispatch the original
   native continuation; the public Owner response remains guarded until that
   whole branch path is connected. *)
let test_operation_response_preserves_producer_g ~canonical_intent ~fault () =
  Adopted_workspace.with_adopted None @@ fun () ->
  let root=Filename.temp_dir "branch-response-producer-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;Fs_compat.set_fs env#fs;
  Server_startup_state.mark_state_ready ();
  let module Semantic=Keeper_semantic_execution in
  let module Native=Keeper_native_call in
  let value=function Ok value -> value | Error detail -> fail detail in
  let journal_ok result=Result.map_error Keeper_chat_operation_store.error_to_string result |> value in
  let physical result=Result.map_error Response.installation_error_to_string result |> value in
  let workspace=Workspace.default_config root in
  ignore (Workspace.init workspace ~agent_name:(Some "branch-response-test"));
  let owned=pending ~run_id:"original-branch-run" ~request_id:"original-branch-question" in
  let original=source_checkpoint owned in
  let keeper_name=original.agent_name in
  let meta=Masc_test_deps.meta_of_json_fixture (`Assoc ["name",`String keeper_name;
    "trace_id",`String original.session_id;"activation_mode",`String "manual"]) |> value in
  Keeper_meta_store.replace_snapshot workspace meta |> value;
  let operation_id=Keeper_chat_operation.Operation_id.of_string "original-branch-response" |> value in
  let frame=Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
    (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation operation_id)) |> Result.get_ok in
  Keeper_repetition_context.save original.context frame;
  let session_dir=Keeper_types_support.keeper_session_dir workspace original.session_id in
  Fs_compat.mkdir_p session_dir;
  let canonical=Store.agent_core_checkpoint_path ~session_dir ~session_id:original.session_id in
  let save checkpoint = match Store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes ~session_dir ~history_retained:0 checkpoint with
    | Ok (Store.Saved _) -> () | Ok (Stale_noop _) | Error _ -> fail "physical canonical fixture was not installed" in
  let reference=Store.retain_exact_snapshot ~session_dir (exact original)
    |> Store.require_confirmed_installation |> Result.get_ok in
  save original;
  let waiting=Semantic.input_wait ~checkpoint:reference ~pending:owned |> value in
  let path=Keeper_chat_operation_store.path_for_keeper ~keepers_runtime_dir:(Workspace.keepers_runtime_dir workspace) ~keeper_name in
  Fs_compat.mkdir_p (Filename.dirname path);
  let with_journal f =
    let journal=Keeper_chat_operation_store.open_or_create ~path |> journal_ok in
    Fun.protect ~finally:(fun () -> Keeper_chat_operation_store.For_testing.clear_commit_fault ();Keeper_chat_operation_store.close journal |> journal_ok)
      (fun () -> f journal) in
  let operation,recorded,old_receipt=with_journal (fun journal ->
    Keeper_chat_operation_queue.submit journal ~now:1. ~operation_id ~source:(`Assoc []) ~input:(`String "original invocation") |> journal_ok |> ignore;
    let operation=Keeper_chat_operation_queue.claim_next journal ~now:2. |> journal_ok |> Option.get in
    let call_id="019a0010-1000-7000-8000-000000000051" in
    let locator=Core.Agent.execution_locator_of_yojson (`Assoc ["version",`Int 1;"run_id",`String "execution-run-original-branch-response"]) |> value in
    let call=Native.create ~call_id ~runtime_id:"native.primary" ~operation_digest:operation.execution_digest
      ~api:Native.Continue_from_checkpoint ~seed_checkpoint:reference ~locator |> value in
    Keeper_chat_native_call.update_direct_native_call journal ~now:3. ~operation_id ~execution_digest:operation.execution_digest
      (Native.Bind {observed=Native.No_native_call;call}) |> journal_ok;
    Keeper_chat_native_call.update_direct_input_checkpoint journal ~now:4. ~operation_id ~execution_digest:operation.execution_digest
      ~call_id ~observed:reference ~observed_input:None ~checkpoint:reference |> journal_ok |> ignore;
    Keeper_chat_native_call.update_direct_native_call journal ~now:5. ~operation_id ~execution_digest:operation.execution_digest
      (Native.Terminal {call_id;disposition={Core.Agent.outcome=Core.Agent.Terminal_succeeded;recovery=Core.Agent.Retire}}) |> journal_ok;
    Keeper_chat_input_wait.defer_direct_input_wait journal ~now:6. ~operation_id ~execution_digest:operation.execution_digest ~waiting |> journal_ok |> ignore;
    if not canonical_intent then operation,None,None else
    let source={original with Core.Checkpoint.messages=original.messages @ [Core.Types.assistant_msg "original operation later source"]} in
    save source;
    let authority=Response.authorize ~session_root:(Filename.dirname session_dir) ~operation_id ~waiting
      ~destination:Semantic.Canonical_input ~recorded:None in
    let plan=Response.prepare_installation ~net:env#net ~authority ~response:Core.Hooks.Declined |> physical in
    let intent=Response.planned_intent plan in
    Keeper_chat_input_wait.prepare_direct_input_response journal ~now:7. ~operation_id ~execution_digest:operation.execution_digest ~intent |> journal_ok;
    let receipt=Response.install plan |> physical in
    operation,Some intent,Some receipt) in
  let newer_pending=pending ~run_id:"independent-global-run" ~request_id:"independent-global-question" in
  let newer_pending={newer_pending with request={newer_pending.request with question="Independent global question?"}} in
  let context=Core.Context.copy original.context in
  Core.Context.set context "independent-global-context" (`String "preserve this context");
  let independent=Keeper_execution_scope_id.autonomous_admission
    (Uuidm.of_string "00000000-0000-4000-8000-000000000009" |> Option.get) in
  let frame=Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
    (Keeper_repetition_snapshot.Fresh independent) |> Result.get_ok in
  Keeper_repetition_context.save context frame;
  let newer={original with Core.Checkpoint.context;turn_count=original.turn_count+1;
    messages=original.messages @ [Core.Types.assistant_msg "independent later history"];
    pending_input=Some newer_pending;working_context=Some (`Assoc ["independent",`Bool true])} in
  let newer_snapshot=exact newer in
  let g=Store.exact_snapshot_reference newer_snapshot in

  Eio.Switch.run (fun owner_sw ->
    Keeper_owner_registry.install_from_store ~sw:owner_sw ~operation_runner:None workspace |> prepared |> ignore;
    let owner=Keeper_owner_registry.get ~base_path:root ~keeper_name |> prepared in
    (match Keeper_owner.run_autonomous_turn owner (fun () ->
       let producer=Keeper_input_checkpoint_producer.prepare ~base_path:root ~keeper_name ~session_dir
         ~trace_id:meta.runtime.trace_id ~source:(Some (Keeper_turn_history.Full original)) |> prepared in
       ignore (Keeper_input_checkpoint_producer.publish_autonomous producer (Keeper_turn_history.Full newer) |> prepared);
       save newer) with
     | Ok (`Ran ()) -> () | Ok (`Busy _ | `Interrupted) | Error _ -> fail "independent Producer did not publish G");
    (* Do not expose a successful response before the native branch path exists. *)
    (match Keeper_owner.respond_direct_input_wait owner ~net:env#net ~operation_id ~observed:waiting ~response:Core.Hooks.Declined with
     | Error (Keeper_owner.Response_owner_error (Keeper_owner_error.Operation_rejected (Keeper_chat_operation_store.Invalid_input _))) -> ()
     | Error _ | Ok _ -> fail "public Owner accepted an unsupported branch continuation");
    check bool "guard preserves the original exact waiting operation" true
      (Option.equal Semantic.equal_input_wait (Some waiting) (Keeper_owner.direct_input_wait owner ~operation_id |> prepared));
    ignore (Keeper_owner.begin_stopping owner |> prepared));
  let g_bytes=Fs_compat.load_file canonical in
  let authority=Response.authorize ~session_root:(Filename.dirname session_dir) ~operation_id ~waiting
    ~destination:Semantic.Operation_input ~recorded in
  let plan=Response.prepare_installation ~net:env#net ~authority ~response:Core.Hooks.Declined |> physical in
  let branched=Response.planned_intent plan in
  (match recorded with
   | None -> check bool "fresh branch derives from exact retained W" true (Keeper_checkpoint_ref.equal reference branched.source)
   | Some prior ->
     check bool "promotion preserves original source and consumed candidate" true
       (Semantic.continues_input_response_intent ~previous:prior ~next:branched
         && Keeper_checkpoint_ref.equal prior.candidate branched.candidate));
  let check_g journal =
    check string "operation branch never rewrites canonical G" g_bytes (Fs_compat.load_file canonical);
    check bool "operation branch never replaces global input G" true
      (Keeper_chat_input_checkpoint.input_checkpoint journal ~trace_id:meta.runtime.trace_id |> journal_ok=Keeper_chat_operation_store.Input_observed g);
    let retained=Store.load_retained_exact_snapshot ~session_dir ~reference:g |> Result.get_ok in
    check bool "G keeps other pending context and its complete content" true
      (Keeper_checkpoint_ref.equal (Store.exact_snapshot_reference retained) g) in
  with_journal (fun journal ->
    Keeper_chat_input_wait.prepare_direct_input_response journal ~now:8. ~operation_id ~execution_digest:operation.execution_digest ~intent:branched |> journal_ok;
    let actual=Keeper_chat_input_wait.direct_input_response_intent journal ~operation_id |> journal_ok |> Option.get in
    Option.iter (fun receipt -> check bool "old canonical receipt cannot match promoted destination" false
      (Semantic.equal_input_response_intent actual (Response.installed_intent receipt))) old_receipt;
    let receipt=Response.install plan |> physical in
    check bool "fresh branch receipt stays bound to its captured authority" true (Response.belongs_to receipt authority);
    (match fault with None -> () | Some fault -> Keeper_chat_operation_store.For_testing.fail_next_commit fault);
    let result=Keeper_chat_input_wait.resolve_direct_input_wait journal ~now:9. ~operation_id ~execution_digest:operation.execution_digest
      ~installed:(Response.installed_intent receipt) in
    (match fault,result with
     | None,Ok () -> () | Some _,Error (Keeper_chat_operation_store.Store_unavailable _) -> ()
     | (Some _ | None),(Ok () | Error _) -> fail "branch resolution did not preserve actual commit uncertainty");
    Keeper_chat_operation_store.For_testing.clear_commit_fault ();check_g journal);
  with_journal (fun journal ->
    check_g journal;
    let remaining=Keeper_chat_input_wait.direct_input_wait journal ~operation_id |> journal_ok in
    (match remaining with
     | None -> ()
     | Some waiting ->
       let recorded=Keeper_chat_input_wait.direct_input_response_intent journal ~operation_id |> journal_ok in
       let fresh=Response.authorize ~session_root:(Filename.dirname session_dir) ~operation_id ~waiting
         ~destination:Semantic.Operation_input ~recorded in
       let plan=Response.prepare_installation ~net:env#net ~authority:fresh ~response:Core.Hooks.Declined |> physical in
       let receipt=Response.install plan |> physical in
       Keeper_chat_input_wait.resolve_direct_input_wait journal ~now:10. ~operation_id ~execution_digest:operation.execution_digest
         ~installed:(Response.installed_intent receipt) |> journal_ok);
    let branch=Keeper_chat_input_wait.direct_input_branch journal ~operation_id |> journal_ok |> Option.get in
    check bool "reopened branch preserves exact original wait and consumed C" true
      (Semantic.equal_input_wait branch.origin waiting && Keeper_checkpoint_ref.equal branch.checkpoint branched.candidate);
    (match Keeper_chat_input_wait.resolve_direct_input_wait journal ~now:11. ~operation_id ~execution_digest:operation.execution_digest
        ~installed:branched with
     | Error _ -> () | Ok () -> fail "duplicate branch response was accepted");
    check_g journal)

let () =
  run "Keeper stored input response"
    [ "independent branch response primitives",
      [test_case "fresh response preserves actual Producer G and other pending" `Quick
         (test_operation_response_preserves_producer_g ~canonical_intent:false ~fault:None);
       test_case "canonical intent promotes with same consumed C after actual Producer G" `Quick
         (test_operation_response_preserves_producer_g ~canonical_intent:true ~fault:None);
       test_case "branch precommit failure reopens exact physical intent" `Quick
         (test_operation_response_preserves_producer_g ~canonical_intent:true ~fault:(Some Keeper_chat_operation_store.For_testing.Fail_before_commit));
       test_case "uncertain committed branch response preserves actual G after reopen" `Quick
         (test_operation_response_preserves_producer_g ~canonical_intent:true ~fault:(Some Keeper_chat_operation_store.For_testing.Fail_after_commit))];
      "physical response ownership",
      [test_case "same pending cannot discard retained context working-context tools MCP or turn" `Quick test_install_refuses_stale_nonhistory];
      "autonomous input ownership",
      [ test_case "consumed answer lineage survives settlement and rejects stale sources" `Quick
          test_autonomous_input_owner_rejects_lost_response_lineage
      ; test_case "a tail answers as its whole history does" `Quick
          test_a_tail_answers_as_its_whole_history
      ; test_case "superseded retained input checkpoint recovers on next turn" `Quick
          test_superseded_retained_input_checkpoint_recovers_on_next_turn ];
      "candidate preparation",
      [ test_case "canonical responses preserve full source metadata" `Quick
          test_canonical_response_preserves_complete_checkpoint
      ; test_case "stale run, request and exact source are refused" `Quick
          test_stale_run_request_and_source_are_refused ] ]
