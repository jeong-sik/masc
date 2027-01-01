open Masc
let require = function Ok value -> value | Error message -> Alcotest.fail message
let member = Yojson.Safe.Util.member
let with_base f =
  let path = Filename.temp_file "keeper_draft_bundle" "" in Sys.remove path; Unix.mkdir path 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree path) (fun () -> f (Unix.realpath path))
let run_tool_raw (tool : Agent_core.Tool.t) input =
  let invocation = Agent_core.Tool_contract.Invocation.create ~tool_use_id:(Random_id.uuid_v7 ()) ~turn:0
      ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1; execution_mode = Agent_core.Tool_contract.Serial }
      ~completion:(Agent_core.Tool.completion tool) in
  match tool.handler (Agent_core.Tool.Execution_env.create ~invocation ()) input with
  | Ok output -> output.Agent_core.Llm_provider.Types.content
  | Error error -> Alcotest.fail error.Agent_core.Llm_provider.Types.message
let run_tool tool input = Yojson.Safe.from_string (run_tool_raw tool input)
let with_bundle f = with_base (fun base_path ->
  Masc_test_deps.with_workspace base_path (fun () ->
    Config_dir_resolver.reset ();
    Fun.protect ~finally:Config_dir_resolver.reset (fun () ->
      ignore (Masc_test_deps.init_unified_tool_registry ());
      let meta = Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String "other-editor"; "trace_id", `String "discovery-trace"]) |> require in
      let ctx = Keeper_tool_call_log.create_turn_ctx_cell () in
      Keeper_tool_call_log.set_turn_context ~cell:ctx ~agent_name:meta.name ~trace_id:"discovery-trace" ~turn:0 ~keeper_turn_id:17 ();
      let bundle = Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
          ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
          ~config:(Workspace.default_config base_path) ~meta
          ~publication_recovery:{ provider = Keeper_publication_recovery_availability.non_runtime_provider; keeper_name = meta.name }
          ~ctx_snapshot:(Keeper_context_runtime.create ~eio:true ~system_prompt:"artifact discovery fixture") ~turn_ctx_cell:ctx () in
      let named name =
        match List.find_opt (fun (tool : Agent_core.Tool.t) -> tool.schema.name = name) bundle.tools with
        | Some tool -> tool
        | None -> Alcotest.failf "Keeper bundle does not offer %s" name in
      Fun.protect ~finally:bundle.cleanup (fun () -> f ~base_path named))))

let test_discovery_bundle () =
  with_bundle (fun ~base_path named ->
        let tool = named "keeper_artifact_draft" in
        let request = Published_artifact.request_of_json (`Assoc ["title", `String "shared report"; "summary", `String "fixture";
          "format", `String "markdown"; "content", `String "other author's exact source"]) |> require in
        let artifact, _ = Published_artifact_store.publish ~base_path ~author:"first-author" request
          |> Result.map_error Published_artifact_store.error_message |> require in
        let found = run_tool tool (`Assoc ["action", `String "find"; "query", `String "shared report"]) in
        let candidates = member "artifacts" found |> Yojson.Safe.Util.to_list in
        Alcotest.(check string) "bundle finds another author" artifact.id
          (member "id" (List.hd candidates) |> Yojson.Safe.Util.to_string);
        let read_latest = member "read_latest" (List.hd candidates) in
        let published = run_tool tool read_latest in
        let data = member "structured_content" published in
        Alcotest.(check string) "model receives the published source" "other author's exact source"
          (member "content" data |> Yojson.Safe.Util.to_string);
        Alcotest.(check bool) "typed publication has a durable result manifest" true
          (member "artifact_manifest" published <> `Null);
        let source = String.concat "" (List.init 2000 (fun i ->
          Printf.sprintf "줄 %04d: \"source\"\r\n" i)) in
        let update = Published_artifact.request_of_json (`Assoc [
          "id", `String artifact.id; "expected_revision", `Int 1;
          "title", `String "shared report"; "summary", `String "large revision";
          "format", `String "markdown"; "content", `String source]) |> require in
        ignore (Published_artifact_store.publish ~base_path ~author:"second-author" update
          |> Result.map_error Published_artifact_store.error_message |> require);
        (* The same arguments must follow the publication even when another
           author has updated it and the new body needs a paged read. *)
        let output = run_tool_raw tool read_latest in
        let reference = match Tool_output.decode_from_agent_core output with
          | Tool_output.Decoded reference -> reference
          | Tool_output.Not_marker -> Alcotest.fail "large published result did not produce a marker"
          | Tool_output.Invalid_marker { detail } -> Alcotest.fail detail in
        Alcotest.(check string) "marker identifies a result manifest"
          Tool_output.artifact_manifest_mime reference.mime;
        Alcotest.(check bool) "manifest exceeds the inline limit" true
          (reference.bytes > Common.max_tool_result_wire_bytes);
        let reader = named "keeper_artifact_read" in
        let bytes = Buffer.create reference.bytes in
        let rec collect offset pages =
          let wire = run_tool_raw reader (`Assoc ["sha256", `String (Agent_core_sha256.to_hex reference.sha256);
            "offset", `Int offset]) in
          Alcotest.(check bool) "reader page stays inline" true
            (not (Tool_output.is_marker wire) && String.length wire <= Common.max_tool_result_wire_bytes);
          let page = Yojson.Safe.from_string wire in
          Alcotest.(check bool) "reader page succeeded" true (member "ok" page = `Bool true);
          Alcotest.(check string) "reader kept the exact reference"
            (Agent_core_sha256.to_hex reference.sha256)
            (member "sha256" page |> Yojson.Safe.Util.to_string);
          Alcotest.(check int) "reader continued at requested offset" offset
            (member "offset" page |> Yojson.Safe.Util.to_int);
          Alcotest.(check int) "reader preserved total size" reference.bytes
            (member "total_bytes" page |> Yojson.Safe.Util.to_int);
          Alcotest.(check string) "reader returned UTF-8" "utf-8"
            (member "encoding" page |> Yojson.Safe.Util.to_string);
          let content = member "content" page |> Yojson.Safe.Util.to_string in
          let next = member "next_offset" page |> Yojson.Safe.Util.to_int in
          Alcotest.(check int) "page byte offset matches payload" next (offset + String.length content);
          Alcotest.(check bool) "each page advances" true (next > offset);
          Buffer.add_string bytes content;
          match member "eof" page with
          | `Bool true ->
            Alcotest.(check int) "last page reaches end" reference.bytes next;
            pages + 1
          | `Bool false -> collect next (pages + 1)
          | _ -> Alcotest.fail "reader page lacks EOF" in
        let pages = collect 0 0 in
        Alcotest.(check bool) "large manifest requires multiple reader pages" true (pages > 1);
        let restored = Buffer.contents bytes |> Yojson.Safe.from_string in
        let data = match Tool_output.artifact_manifest_of_json restored with
          | Tool_output.Decoded_artifact_manifest { structured_content; _ } -> structured_content
          | Tool_output.Not_artifact_manifest | Tool_output.Invalid_artifact_manifest _ ->
            Alcotest.fail "reader did not restore the published result manifest" in
        let latest = member "artifact" data in
        Alcotest.(check string) "restored publication identity" artifact.id
          (member "id" latest |> Yojson.Safe.Util.to_string);
        Alcotest.(check int) "restored latest revision" 2
          (member "revision" latest |> Yojson.Safe.Util.to_int);
        let fields = member "publish_fields" data in
        Alcotest.(check string) "paged source keeps the publication id" artifact.id
          (member "id" fields |> Yojson.Safe.Util.to_string);
        Alcotest.(check int) "paged source protects the revision actually read" 2
          (member "expected_revision" fields |> Yojson.Safe.Util.to_int);
        Alcotest.(check string) "restored exact published bytes" source
          (member "content" data |> Yojson.Safe.Util.to_string))

let test_revision_links () =
  with_bundle (fun ~base_path named ->
    let publish = named "keeper_artifact_publish" and draft = named "keeper_artifact_draft" in
    let receipt tool args =
      match Tool_output.artifact_result_envelope_of_json (run_tool tool args) with
      | Tool_output.Decoded_artifact_result_envelope { structured_content; _ } -> structured_content
      | Tool_output.Not_artifact_result_envelope -> Alcotest.fail "missing publication receipt"
      | Tool_output.Invalid_artifact_result_envelope { detail } -> Alcotest.fail detail in
    let report fields =
      `Assoc (["title", `String "Progress"; "summary", `String "Report";
               "format", `String "markdown"; "content", `String "# Progress\n"] @ fields) in
    let first = receipt publish (report ["task_id", `String "task-1"; "goal_id", `String "goal-1"]) in
    let id = member "artifact" first |> member "id" |> Yojson.Safe.Util.to_string in
    let read () = receipt draft (member "read_latest" first) in
    let revise source links =
      report (Yojson.Safe.Util.to_assoc (member "publish_fields" source) @ links) in
    (* Check the typed reason before the model projection folds policy
       refusals and publication conflicts into the same error class. *)
    let refusal args =
      let schema = Keeper_runtime_schemas_toml.artifact_publish in
      match Tool_input_validation.validate ~schema:schema.input_schema ~name:schema.name ~args () with
      | Error rejection -> `Input rejection.violation
      | Ok args ->
        let exec = Keeper_artifact_publish.handle ~base_path ~public_base:None
            ~author:"other-editor" ~args in
        match exec.disposition with
        | Tool_result.Failed reason -> `Publish reason
        | Tool_result.Completed () | Tool_result.Deferred () -> Alcotest.fail "invalid revision was accepted" in
    let original = read () in
    (match refusal (report ["artifact_id", `String id; "expected_revision", `Int 1]) with
     | `Input (Tool_input_validation.Unsupported_fields { fields = ["artifact_id"] }) -> ()
     | _ -> Alcotest.fail "the read-only field should be refused before dispatch");
    (match refusal (revise original ["task_id", `Bool false]) with
     | `Input (Tool_input_validation.Field_errors
         [{ path = "/task_id"; expected = Agent_core.Tool_input_validation.Expected_types _; _ }]) -> ()
     | _ -> Alcotest.fail "a boolean should fail the Task type check");
    (match refusal (revise original ["task_id", `String " "]) with
     | `Publish Tool_result.Policy_rejection -> ()
     | _ -> Alcotest.fail "a blank link should fail the publication policy");
    ignore (receipt publish (revise original ["task_id", `Null]));
    (match refusal (revise original ["goal_id", `Null]) with
     | `Publish Tool_result.Workflow_rejection -> ()
     | _ -> Alcotest.fail "a stale revision should reach the store and conflict");
    ignore (receipt publish (revise (read ()) ["task_id", `String "task-2"; "goal_id", `Null]));
    (* This text-only draft has no file references. Its view arrives inline. *)
    let opened = run_tool draft (`Assoc ["action", `String "open"; "artifact_id", `String id;
                                        "revision", `Int 3]) in
    let publish_draft fields =
      receipt draft (`Assoc (["action", `String "publish"; "target", member "target" opened;
                             "draft_revision", member "rev" opened] @ fields)) in
    ignore (publish_draft ["goal_id", `String "goal-2"]);
    ignore (publish_draft ["task_id", `Null]);
    let recovered = publish_draft ["task_id", `Null; "recover_publication", `Int 5] in
    Alcotest.(check bool) "recovery leaves the same publication" true
      (member "already_current" recovered |> Yojson.Safe.Util.to_bool);
    ignore (publish_draft ["goal_id", `Null]);
    let artifact, _, _ = Published_artifact_store.read ~base_path ~id ~revision:None
      |> Result.map_error Published_artifact_store.error_message |> require in
    let history = List.rev_map (fun (r : Published_artifact.revision) ->
      r.revision, r.task_id, r.goal_id) artifact.revisions in
    Alcotest.(check (list (triple int (option string) (option string))))
      "only explicit changes affect the new revision, including metadata-only drafts"
      [ 1, Some "task-1", Some "goal-1"
      ; 2, None, Some "goal-1"
      ; 3, Some "task-2", None
      ; 4, Some "task-2", Some "goal-2"
      ; 5, None, Some "goal-2"
      ; 6, None, None ] history)

let () = Eio_main.run (fun env ->
  Process_eio.init ~cwd_default:(Eio.Stdenv.fs env) ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
    Alcotest.run "Keeper draft bundle"
      ["runtime", ["workspace discovery through model bundle", `Quick, test_discovery_bundle;
                   "read and revise Task and Goal links", `Quick, test_revision_links]]))
