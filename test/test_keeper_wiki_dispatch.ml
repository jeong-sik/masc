(** Route the real Wiki descriptor through the Agent Core bridge. The
    typed result must reach each dispatch observer once, even if a host
    pre-hook refuses the call after model input validation. *)
open Alcotest
open Masc

(* No connector cable holds an answer in these cases. *)
let no_answer_cable _ ~draft:_ = Ok ()

let test_wiki () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw @@ fun () ->
  let root = Filename.temp_dir "keeper-wiki-observe" "" in
  let config = Workspace.default_config root in
  let keeper_name = "wiki-probe" in
  let meta = match Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name", `String keeper_name; "trace_id", `String "wiki-route"]) with
    | Ok meta -> meta
    | Error error -> fail error in
  let entry = Keeper_registry.For_testing.register ~base_path:config.base_path keeper_name meta in
  let previous = !Keeper_tool_shared_runtime.tag_dispatch_fn in
  Fun.protect ~finally:(fun () ->
    Keeper_tool_shared_runtime.tag_dispatch_fn := previous;
    Tool_dispatch.clear_hooks ();
    Tool_registry.reset ();
    ignore (Keeper_registry.unregister_exact entry);
    Fs_compat.remove_tree root) @@ fun () ->
  Tool_dispatch.clear_hooks ();
  Tool_registry.reset ();
  List.iter (fun schema -> Tool_dispatch.publish ~schema ~tag:Mod_wiki ~binding:Tag_dispatch)
    Tool_wiki.schemas;
  let tool = "masc_wiki_list" in
  let descriptor = match Keeper_tool_descriptor.descriptors_for_internal tool with
    | [d] -> d
    | _ -> fail "missing Wiki descriptor" in
  let calls = ref 0 and decisions = ref [] and reject = ref false in
  Keeper_tool_shared_runtime.tag_dispatch_fn :=
    (fun ~config ~keeper_name ~agent_name ~tag ~name ~args ->
       check bool "wiki tag" true (tag = Tool_dispatch.Mod_wiki);
       incr calls;
       Keeper_tag_dispatch.dispatch ~config ~keeper_name ~agent_name ~tag ~name ~args);
  Tool_dispatch.register_pre_hook (fun ~schema:_ ~name ~args:_ ->
    if !reject && String.equal name tool then
      Tool_dispatch.Reject (Tool_result.error ~tool_name:name ~start_time:(Tool_timing.start ())
        ~failure_class:Tool_result.Workflow_rejection "refuse wiki")
    else Tool_dispatch.Pass);
  Tool_dispatch.register_dispatch_observer (fun outcome result ->
    decisions := (outcome, result) :: !decisions);
  let module Publication = Keeper_publication_recovery_availability in
  let publication_recovery = { Publication.provider = Publication.non_runtime_provider; keeper_name } in
  let handler = Keeper_tools_agent_core_handler.make_keeper_tool_handler ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
      ~name:tool ~model_name:tool ~descriptor ~input_schema:descriptor.input_schema
      ~config ~meta ~publication_recovery
      ~ctx_snapshot:(Keeper_context_runtime.create ~eio:false ~system_prompt:"test")
      ~keeper_turn_id:(fun () -> None) () in
  let rejected : Tool_result.result =
    Tool_result.Failed
      { effect_disposition = Tool_result.Proven_pre_effect
      ; tool_name = tool
      ; class_ = Tool_result.Policy_rejection
      ; message = "rejected"
      ; data_source = Tool_result.Explicit_data (`Assoc ["rejected", `Bool true])
      ; metadata = None
      ; duration_ms = 12.75
      }
  in
  let reject_input ~name rejection =
    Keeper_tools_agent_core_handler.make_keeper_tool_handler ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
      ~name ~input_schema:descriptor.input_schema ~config ~meta ~publication_recovery
      ~ctx_snapshot:(Keeper_context_runtime.create ~eio:false ~system_prompt:"test")
      ~prepare_input:(fun _ -> Error rejection)
      ~keeper_turn_id:(fun () -> None) ()
  in
  let before = Sse.current_id () in
  let invocation =
    Agent_core.Tool_contract.Invocation.create
      ~tool_use_id:"reject" ~turn:1
      ~completion:Agent_core.Tool_contract.Continue_after_success
      ~schedule:
        { planned_index = 0; batch_index = 0; batch_size = 1
        ; execution_mode = Agent_core.Tool_contract.Concurrent
        }
  in
  let failure =
    reject_input ~name:tool rejected ~agent_core_invocation:invocation (`Assoc [])
  in
  check bool "validation failure class reaches this invocation" true
    (Keeper_tool_call_log.consume_disposition ~invocation () =
       Some (Tool_result.Failed Tool_result.Policy_rejection));
  check bool "consumed once" true
    (Option.is_none (Keeper_tool_call_log.consume_disposition ~invocation ()));
  check (float 0.) "producer sample" 12.75 (Tool_result.duration_ms failure);
  check int "no tool invocation" 0 !calls;
  check bool "validation observer" true (!decisions = [Dispatch_outcome.Handled, Some failure]);
  let reported before =
    Sse.get_events_after_for_test before
    |> List.filter_map (fun (delivery : Sse.delivery) ->
      let open Yojson.Safe.Util in
      match delivery.payload with
      | `Assoc _ as json when member "type" json = `String "keeper_tool_call"
                              && member "tool_name" json = `String tool ->
        Some (member "duration_ms" json |> to_int)
      | _ -> None)
  in
  check (list int) "validation event uses the measured interval" [12] (reported before);
  let internal_calls () =
    match Tool_registry.find_stats tool with
    | Some stats -> stats.agent_internal_count
    | None -> 0
  in
  check int "one internal validation observation" 1 (internal_calls ());
  List.iter (fun refused ->
    reject := refused;
    decisions := [];
    calls := 0;
    let count = internal_calls () in
    let before = Sse.current_id () in
    let result = handler (`Assoc []) in
    check int "one internal execution observation" (count + 1) (internal_calls ());
    check (list int) "integer event projects the delivered duration"
      [Keeper_timing.integer_ms (Tool_result.duration_ms result)] (reported before);
    check bool (Tool_result.message result) (not refused) (Tool_result.is_success result);
    check int "tag invocations" (if refused then 0 else 1) !calls;
    check int "one observation" 1 (List.length !decisions);
    match !decisions with
    | [Dispatch_outcome.Handled, Some observed] ->
      check bool "observer receives the returned value" true (observed == result);
      check bool "typed decision" (not refused) (Tool_result.is_success observed);
      if refused then
        check bool "host refusal" true
          (Tool_result.failure_class observed = Some Tool_result.Workflow_rejection)
    | _ -> fail "invalid observer delivery") [false; true];
  reject := false;
  decisions := [];
  let deferred_data = `Assoc ["receipt", `String "waiting"] in
  Keeper_tool_shared_runtime.tag_dispatch_fn :=
    (fun ~config:_ ~keeper_name:_ ~agent_name:_ ~tag:_ ~name ~args:_ ->
      Some (Tool_result.make_deferred ~tool_name:name ~start_time:(Tool_timing.start ())
              ~data:deferred_data ()));
  let before = Sse.current_id () in
  let result = handler (`Assoc []) in
  check bool "deferred receipt is preserved" true
    (match result with
     | Tool_result.Deferred def -> Yojson.Safe.equal def.data deferred_data
     | Completed _ | Failed _ -> false);
  check (list int) "one deferred event"
    [Keeper_timing.integer_ms (Tool_result.duration_ms result)] (reported before);
  check bool "one deferred result" true
    (match !decisions with
      | [Dispatch_outcome.Handled, Some observed] -> observed == result
      | _ -> false);
  check int "each of four calls counted once" 4 (internal_calls ());
  List.iter (fun board_tool ->
    let name = Tool_name.Board_name.to_string board_tool in
    let alias = "Board" in
    let input = `Assoc ["content", `String "private-input"] in
    let validation =
      Tool_result.make_err ~tool_name:alias ~start_time:(Tool_timing.start ())
        ~effect_disposition:Tool_result.Proven_pre_effect
        ~class_:Tool_result.Policy_rejection "private-detail"
    in
    let inconsistent = Tool_result.make_ok ~tool_name:alias
      ~start_time:(Tool_timing.start ()) ~data:input () in
    List.iter (fun rejected ->
      decisions := [];
      let before = Sse.current_id () in
      let result = reject_input ~name rejected input in
      check bool "rejection stays a failure" true (Tool_result.is_failed result);
      check string "handler's internal name" name (Tool_result.tool_name result);
      check bool "one canonical rejection" true
        (match !decisions with
         | [Dispatch_outcome.Handled, Some observed] -> observed == result
         | _ -> false);
      let events = Sse.get_events_after_for_test before
        |> List.filter_map (fun (delivery : Sse.delivery) ->
          match delivery.payload with
          | `Assoc fields when List.assoc_opt "type" fields = Some (`String "keeper_tool_call") ->
            Some fields
          | _ -> None)
      in
      match events with
      | [fields] ->
        check bool "Board visibility policy" true
          (List.assoc_opt "tool_name" fields = Some (`String name)
           && List.assoc_opt "tool_io_redacted" fields = Some (`Bool true));
        List.iter (fun key ->
          check bool "no I/O in Board event" false (List.mem_assoc key fields))
          ["tool_args"; "tool_result"; "tool_args_preview"; "tool_output_preview"; "error_text"]
      | _ -> fail "expected exactly one Board occurrence")
      [validation; inconsistent])
    Tool_name.Board_name.all
;;

let () = run "keeper_wiki_dispatch" [
    "bridge", [test_case "Wiki dispatch reaches observers once" `Quick test_wiki]
  ]
