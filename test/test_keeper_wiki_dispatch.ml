(** Route the real Wiki descriptor through the Agent Core bridge. The
    typed result must reach each dispatch observer once, even if a host
    pre-hook refuses the call after model input validation. *)
open Alcotest
open Masc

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
    ignore (Keeper_registry.unregister_exact entry);
    Fs_compat.remove_tree root) @@ fun () ->
  Tool_dispatch.clear_hooks ();
  Tool_dispatch.register_module_tag ~schemas:Tool_wiki.schemas ~tag:Mod_wiki;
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
  let reject_input =
    Keeper_tools_agent_core_handler.make_keeper_tool_handler ~principal:None
      ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
      ~name:tool ~input_schema:descriptor.input_schema ~config ~meta ~publication_recovery
      ~ctx_snapshot:(Keeper_context_runtime.create ~eio:false ~system_prompt:"test")
      ~prepare_input:(fun _ -> Error rejected)
      ~keeper_turn_id:(fun () -> None) ()
  in
  let before = Sse.current_id () in
  let failure = reject_input (`Assoc []) in
  check (float 0.) "producer sample" 12.75 (Tool_result.duration_ms failure);
  check int "no tool invocation" 0 !calls;
  check bool "validation observer" true (!decisions = [Dispatch_outcome.Handled, Some failure]);
  let reported =
    Sse.get_events_after_for_test before
    |> List.filter_map (fun (delivery : Sse.delivery) ->
      let open Yojson.Safe.Util in
      match delivery.payload with
      | `Assoc _ as json when member "type" json = `String "keeper_tool_call"
                              && member "tool_name" json = `String tool ->
        Some (member "duration_ms" json |> to_int)
      | _ -> None)
  in
  check (list int) "validation event uses the measured interval" [12] reported;
  List.iter (fun refused ->
    reject := refused;
    decisions := [];
    calls := 0;
    let result = handler (`Assoc []) in
    check bool (Tool_result.message result) (not refused) (Tool_result.is_success result);
    check int "tag invocations" (if refused then 0 else 1) !calls;
    check int "one observation" 1 (List.length !decisions);
    match !decisions with
    | [Dispatch_outcome.Handled, Some observed] ->
      check bool "typed decision" (not refused) (Tool_result.is_success observed);
      if refused then
        check bool "host refusal" true
          (Tool_result.failure_class observed = Some Tool_result.Workflow_rejection)
    | _ -> fail "invalid observer delivery") [false; true]
;;

let () = run "keeper_wiki_dispatch" [
    "bridge", [test_case "Wiki dispatch reaches observers once" `Quick test_wiki]
  ]
