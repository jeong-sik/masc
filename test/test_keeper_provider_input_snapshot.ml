open Alcotest
open Masc

module Snapshot = Keeper_provider_input_snapshot
module Wire = Llm_provider.Request_wire_observer

let keeper = "provider-input-fixture"

let temp_dir () =
  let path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-provider-input-%d-%d" (Unix.getpid ()) (Random.bits ()))
  in
  Unix.mkdir path 0o700;
  path
;;

let rec rm_rf path =
  match Unix.lstat path with
  | { st_kind = Unix.S_DIR; _ } ->
    Sys.readdir path |> Array.iter (fun entry -> rm_rf (Filename.concat path entry));
    (try Unix.rmdir path with
     | Unix.Unix_error _ -> ())
  | _ ->
    (try Unix.unlink path with
     | Unix.Unix_error _ -> ())
  | exception Unix.Unix_error _ -> ()
;;

let with_workspace_env f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = temp_dir () in
  Eio.Switch.run
  @@ fun sw ->
  Eio.Switch.on_release sw (fun () -> rm_rf dir);
  let config = Workspace_core.default_config dir in
  ignore (Workspace_core.init config ~agent_name:(Some "test"));
  f env sw config
;;

let with_workspace f =
  with_workspace_env (fun _env _sw config -> f config)
;;

let wire : Wire.observation =
  { phase = Wire.Pre_dispatch_serialization
  ; capture_id = Some "capture-fixture"
  ; provider = "openai-compatible"
  ; model = "fixture-model"
  ; http_codec = "anthropic-messages"
  ; stream = true
  ; body_bytes = 8192
  ; body_sha256 = String.make 64 'a'
  ; message_rows = None
  }
;;

let message = Agent_core.Types.text_message Agent_core.Types.User "remember exact fact"

let tool =
  Agent_core.Tool.create
    ~name:"masc_status"
    ~description:"read current status"
    ~parameters:[]
    (fun _ -> Ok { Agent_core.Types.content = "ok"; content_blocks = None; _meta = None })
;;

let capture_for ?reply_request_node_id ?(messages = [ message ]) ?(wire = wire)
      config keeper absolute_turn =
  Snapshot.write_best_effort
    ~config
    ~keeper
    ~trace_id:"trace-provider-input"
    ~absolute_turn
    ~runtime_profile:"local"
    ~reply_request_node_id
    ~automatic_memory_digest:None
    ~wire
    ~system_prompt:"exact system prompt"
    ~messages
    ~tools:[ tool ]
;;

let write_for ?reply_request_node_id config keeper absolute_turn =
  ignore (capture_for ?reply_request_node_id config keeper absolute_turn)

let write ?reply_request_node_id config absolute_turn =
  write_for ?reply_request_node_id config keeper absolute_turn

let turn_ref absolute_turn =
  Ids.Turn_ref.make ~trace_id:"trace-provider-input" ~absolute_turn
;;

let read_for config keeper absolute_turn =
  match Snapshot.read_manifest ~config ~keeper ~turn_ref:(turn_ref absolute_turn) with
  | Ok manifest -> manifest
  | Error error ->
    failf "provider input read failed: %s" (Snapshot.read_error_to_string error)
;;

let read config absolute_turn = read_for config keeper absolute_turn

let read_part config absolute_turn index =
  Snapshot.read_part ~config ~keeper ~turn_ref:(turn_ref absolute_turn) ~index
;;

let prompt_sha (manifest : Snapshot.manifest) =
  match manifest.mf_parts with
  | { part_kind = Snapshot.System_prompt; part_sha256; _ } :: _ -> part_sha256
  | _ -> fail "the system prompt is not the first part"
;;

let blob_path store sha256 =
  let hex = Agent_core_sha256.to_hex sha256 in
  Filename.concat
    (Filename.concat (Tool_blob_store.root_dir store) (String.sub hex 0 2))
    hex
;;

(* The manifest is what a client parses, so its [wire] is pinned here as
   JSON rather than through the observation's own encoder. *)
let test_manifest_wire_is_public_json () =
  with_workspace (fun config ->
    let wire =
      { wire with message_rows =
        Some (Wire.Grouped { input_message_count = 1; source_indices_by_wire_row = [ [ 0 ] ] }) }
    in
    ignore (capture_for ~wire config keeper 7);
    let manifest = read config 7 in
    check bool "snapshot still has the existing on-disk wire shape" true
      (Option.is_none manifest.mf_snapshot.wire.message_rows);
    match Snapshot.manifest_to_json manifest with
    | `Assoc fields ->
      (match List.assoc_opt "wire" fields with
       | Some (`Assoc wire) ->
         check (list string) "wire keys"
           [ "body_bytes"; "body_sha256"; "capture_id"; "http_codec"; "model"
           ; "phase"; "provider"; "stream" ]
           (List.sort String.compare (List.map fst wire));
         (match List.assoc_opt "phase" wire with
          | Some (`String "Pre_dispatch_serialization") -> ()
          | Some other ->
            failf "phase is not the constructor name as a string: %s"
              (Yojson.Safe.to_string other)
          | None -> fail "phase is missing");
         (match List.assoc_opt "body_bytes" wire with
          | Some (`Int 8192) -> ()
          | Some _ | None -> fail "body_bytes is not the observed size")
       | Some _ | None -> fail "wire is not an object")
    | _ -> fail "the manifest is not an object")
;;

let test_exact_turn_round_trip () =
  with_workspace (fun config ->
    write config 7;
    let manifest = read config 7 in
    check string "keeper" keeper manifest.mf_snapshot.keeper;
    check int "absolute turn" 7 manifest.mf_snapshot.absolute_turn;
    check string
      "turn ref"
      "trace-provider-input#7"
      (Ids.Turn_ref.to_string manifest.mf_snapshot.turn_ref);
    check string "wire provider" "openai-compatible" manifest.mf_snapshot.wire.provider;
    check int "wire bytes" 8192 manifest.mf_snapshot.wire.body_bytes;
    let manifest_origin json =
      let open Yojson.Safe.Util in
      json |> member "parts" |> index 1 |> member "origin"
    in
    check bool "the original manifest shape is the default" true
      (manifest_origin (Snapshot.manifest_to_json manifest) = `Null);
    check bool "an opted-in reader sees the recorded origin" true
      (manifest_origin (Snapshot.manifest_to_json ~include_message_origin:true manifest)
       = `String "conversation");
    (match manifest.mf_parts with
     | [ { part_index = 0; part_kind = Snapshot.System_prompt; _ }
       ; { part_index = 1
         ; part_kind =
             Snapshot.Message
               { role = Agent_core.Types.User; origin = Some Conversation }
         ; _
         }
       ; { part_index = 2; part_kind = Snapshot.Tool_schema { name = "masc_status" }; _ }
       ] -> ()
     | parts -> failf "expected prompt, message, schema; got %d parts" (List.length parts));
    let forged_role json =
      match json with
      | `Assoc fields ->
        `Assoc
          (List.map
             (fun (key, value) ->
                if String.equal key "messages" then
                  ( key
                  , match value with
                    | `List (message :: rest) -> (
                        match message with
                        | `Assoc message_fields ->
                          `List
                            ( (`Assoc
                                 (List.map
                                    (fun (field, field_value) ->
                                       if String.equal field "role" then
                                         (field, `String "narrator")
                                       else (field, field_value))
                                    message_fields))
                              :: rest )
                        | other -> `List (other :: rest) )
                    | other -> other )
                else (key, value))
             fields)
      | other -> other
    in
    check
      bool
      "a stored role no reader knows is refused at decode"
      true
      (Result.is_error
         (Snapshot.of_json (forged_role (Snapshot.to_json manifest.mf_snapshot))));
    List.iter
      (fun (part : Snapshot.part) ->
         match read_part config 7 part.part_index with
         | Error error ->
           failf "part %d read failed: %s" part.part_index
             (Snapshot.read_error_to_string error)
         | Ok content ->
           check bool "the part read is the part listed" true (content.pc_part = part);
           check int "bytes" part.part_bytes (String.length content.pc_text);
           check string "sha256 of the bytes" (Agent_core_sha256.to_hex part.part_sha256)
             (Agent_core_sha256.hex content.pc_text))
      manifest.mf_parts;
    (match read_part config 7 0 with
     | Ok content -> check string "system prompt" "exact system prompt" content.pc_text
     | Error error -> failf "%s" (Snapshot.read_error_to_string error));
    match read_part config 7 1 with
    | Ok content ->
      let part_origin json = Yojson.Safe.Util.(json |> member "part" |> member "origin") in
      check bool "the original part shape is the default" true
        (part_origin (Snapshot.part_content_to_json content) = `Null);
      check bool "an opted-in exact part reports the same origin" true
        (part_origin (Snapshot.part_content_to_json ~include_message_origin:true content)
         = `String "conversation");
      check bool
        "message bytes are the serialised message"
        true
        (Yojson.Safe.equal
           (`Assoc
             [ "role", `String "user"
             ; "origin", `String "conversation"
             ; ( "content_blocks"
               , `List
                   [ `Assoc
                       [ "type", `String "text"
                       ; "text", `String "remember exact fact"
                       ]
                   ] )
             ])
           (Yojson.Safe.from_string content.pc_text))
    | Error error -> failf "%s" (Snapshot.read_error_to_string error))
;;

let test_exact_snapshot_field_sets () =
  with_workspace (fun config ->
    write config 7;
    let snapshot = Snapshot.to_json (read config 7).mf_snapshot in
    let fields = Yojson.Safe.Util.to_assoc in
    let replace key value json =
      `Assoc (List.map (fun (name, previous) ->
        name, if String.equal name key then value else previous) (fields json)) in
    let first key =
      snapshot |> fields |> List.assoc key |> Yojson.Safe.Util.to_list |> List.hd in
    let check_object label object_json restore =
      let object_fields = fields object_json in
      let first_field = List.hd object_fields in
      let remaining = List.tl object_fields in
      let admit fields = Result.is_ok (Snapshot.of_json (restore (`Assoc fields))) in
      check bool (label ^ " accepts reordered fields") true (admit (List.rev object_fields));
      check bool (label ^ " rejects a missing field") false (admit remaining);
      check bool (label ^ " rejects an unknown field at equal length") false
        (admit (("unknown", `Null) :: remaining));
      check bool (label ^ " rejects a duplicate replacing another field") false
        (admit (first_field :: first_field :: List.tl remaining)) in
    check_object "snapshot" snapshot Fun.id;
    check_object "artifact" (snapshot |> fields |> List.assoc "system_prompt")
      (fun value -> replace "system_prompt" value snapshot);
    check_object "message" (first "messages")
      (fun value -> replace "messages" (`List [value]) snapshot);
    let message_fields = fields (first "messages") in
    let with_message fields = replace "messages" (`List [ `Assoc fields ]) snapshot in
    let read_message_origin snapshot =
      snapshot |> fields |> List.assoc "messages" |> Yojson.Safe.Util.to_list
      |> List.hd |> fields |> List.assoc_opt "origin"
    in
    (match Snapshot.of_json (with_message (List.remove_assoc "origin" message_fields)) with
     | Ok row ->
       check bool "an old snapshot has no inferred origin" true
         (Option.is_none (read_message_origin (Snapshot.to_json row)))
     | Error reason -> failf "legacy snapshot was refused: %s" reason);
    let unknown_origin = replace "origin" (`String "invented") (first "messages") in
    check bool "an unknown recorded origin is refused" true
      (Result.is_error (Snapshot.of_json (replace "messages" (`List [ unknown_origin ]) snapshot)));
    check_object "tool schema" (first "tool_schemas")
      (fun value -> replace "tool_schemas" (`List [value]) snapshot))
;;

let test_shared_pool_and_nested_worker_round_trip () =
  with_workspace_env (fun env sw config ->
    let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
    let previous = Domain_pool_ref.get () in
    Domain_pool_ref.set pool;
    let restore_pool () =
      match previous with
      | None -> Domain_pool_ref.clear_for_tests ()
      | Some previous -> Domain_pool_ref.set previous
    in
    Fun.protect ~finally:restore_pool (fun () ->
      let check_turn absolute_turn expected_prompt =
        let manifest = read config absolute_turn in
        check int "all parts retained" 3 (List.length manifest.mf_parts);
        List.iter
          (fun (part : Snapshot.part) ->
             match read_part config absolute_turn part.part_index with
             | Error error -> failf "%s" (Snapshot.read_error_to_string error)
             | Ok content ->
               check int "part byte count" part.part_bytes (String.length content.pc_text);
               check string "part digest" (Agent_core_sha256.to_hex part.part_sha256)
                 (Agent_core_sha256.hex content.pc_text);
               if part.part_index = 0 then
                 check string "system prompt" expected_prompt content.pc_text)
          manifest.mf_parts
      in
      write config 7;
      check_turn 7 "exact system prompt";
      let caller_domain = (Domain.self () :> int) in
      (* Occupy the one worker's full capacity. Both snapshot pool adapters
         must run inline here instead of submitting back to that worker. *)
      Domain_pool.submit_cpu ~name:__FUNCTION__ pool (fun () ->
        check bool "the enclosing job runs on the worker" true
          ((Domain.self () :> int) <> caller_domain);
        ignore (Snapshot.write_best_effort
          ~config
          ~keeper
          ~trace_id:"trace-provider-input"
          ~absolute_turn:8
          ~runtime_profile:"local"
          ~reply_request_node_id:None
          ~automatic_memory_digest:None
          ~wire
          ~system_prompt:"new prompt from the worker"
          ~messages:[ message ]
          ~tools:[ tool ]));
      check_turn 8 "new prompt from the worker"))
;;

(* The list answers from the row alone. With every blob gone the parts are
   still listed, and only reading a part reports the absent blob. *)
let test_the_list_reads_no_blob () =
  with_workspace (fun config ->
    let runtime_message =
      Agent_core.Types.make_message
        ~origin:System_context
        ~role:User
        [ Agent_core.Types.text_block "runtime context" ]
    in
    ignore (capture_for ~messages:[ message; runtime_message ] config keeper 7);
    let store = Tool_blob_store.create ~base_path:config.base_path in
    List.iter
      (fun sha256 -> Sys.remove (blob_path store sha256))
      (Result.get_ok (Tool_blob_store.list_all_putting_back store));
    (match (read config 7).mf_parts with
     | [ { part_kind = Snapshot.System_prompt; _ }
       ; { part_index = 1
         ; part_kind =
             Snapshot.Message
               { role = Agent_core.Types.User; origin = Some Conversation }
         ; _
         }
       ; { part_index = 2
         ; part_kind =
             Snapshot.Message
               { role = Agent_core.Types.User; origin = Some System_context }
         ; _
         }
       ; { part_kind = Snapshot.Tool_schema _; _ }
       ] -> ()
     | _ -> fail "manifest should retain different origins for the same role without opening blobs");
    match read_part config 7 0 with
    | Error (Snapshot.Artifact_unreadable (Keeper_capture_row.Missing _)) -> ()
    | Error error ->
      failf "expected a missing artifact, got %s" (Snapshot.read_error_to_string error)
    | Ok _ -> fail "a removed blob was read")
;;

let test_a_part_the_row_does_not_list_is_refused () =
  with_workspace (fun config ->
    write config 7;
    List.iter
      (fun index ->
         match read_part config 7 index with
         | Error (Snapshot.Part_not_found { index = refused; _ }) ->
           check int "the index asked for is refused" index refused
         | Error error ->
           failf "expected Part_not_found, got %s" (Snapshot.read_error_to_string error)
         | Ok _ -> failf "part %d was read from a row that lists 3" index)
      [ 3; -1 ])
;;

let test_repeated_history_is_content_deduplicated () =
  with_workspace (fun config ->
    write config 7;
    let store = Tool_blob_store.create ~base_path:config.base_path in
    let artifact_set () =
      Result.get_ok (Tool_blob_store.list_all_putting_back store)
      |> List.map Agent_core_sha256.to_hex
      |> List.sort String.compare
    in
    let first = artifact_set () in
    let first_snapshot = read config 7 in
    let snapshot_json =
      Snapshot.to_json first_snapshot.mf_snapshot |> Yojson.Safe.to_string
    in
    check bool
      "snapshot row does not preview the system prompt"
      false
      (String_util.contains_substring snapshot_json "exact system prompt");
    check bool
      "snapshot row does not preview message text"
      false
      (String_util.contains_substring snapshot_json "remember exact fact");
    let prompt_path = blob_path store (prompt_sha first_snapshot) in
    let sentinel_mtime = 1_500_000_000. in
    Unix.utimes prompt_path sentinel_mtime sentinel_mtime;
    write config 8;
    let second = artifact_set () in
    check (list string) "same content keeps the same artifact set" first second;
    check int "system, message, and schema blobs" 3 (List.length second);
    check (float 0.001)
      "a repeated artifact is not rewritten"
      sentinel_mtime
      (Unix.stat prompt_path).st_mtime;
    ignore (read config 7);
    ignore (read config 8))
;;

let test_malformed_latest_snapshot_is_not_used_for_reuse () =
  with_workspace (fun config ->
    write config 7;
    let store = Tool_blob_store.create ~base_path:config.base_path in
    let first_snapshot = read config 7 in
    let prompt_path = blob_path store (prompt_sha first_snapshot) in
    let sentinel_mtime = 1_500_000_000. in
    Unix.utimes prompt_path sentinel_mtime sentinel_mtime;
    Dated_jsonl.append
      (Keeper_types_support.keeper_provider_input_store config keeper)
      (`Assoc [ "schema", `String "broken" ]);
    write config 8;
    check bool
      "malformed newest row forces a fresh durable write"
      true
      (Float.abs ((Unix.stat prompt_path).st_mtime -. sentinel_mtime) > 0.001);
    ignore (read config 8))
;;

let test_new_owner_and_malformed_history_reuse_verified_blobs () =
  with_workspace_env (fun _env sw config ->
    write config 7;
    let first = read config 7 in
    let store = Tool_blob_store.create ~base_path:config.base_path in
    let originals =
      List.map
        (fun (part : Snapshot.part) ->
          let path = blob_path store part.part_sha256 in
          let fd = Unix.openfile path [ Unix.O_RDONLY ] 0 in
          Eio.Switch.on_release sw (fun () -> Unix.close fd);
          path, Unix.fstat fd)
        first.mf_parts
    in
    let check_originals () =
      List.iter
        (fun (path, before) ->
          let after = Unix.stat path in
          check bool "verified physical blob is retained" true
            (before.Unix.st_dev = after.Unix.st_dev
             && before.Unix.st_ino = after.Unix.st_ino))
        originals
    in
    let other = "provider-input-other-owner" in
    (* This owner has no previous snapshot from which to borrow a reuse map. *)
    write_for config other 7;
    check bool "another owner retains the exact ordered parts" true
      (first.mf_parts = (read_for config other 7).mf_parts);
    check_originals ();
    (* Invalid owner history supplies no authority. The unchanged physical
       blobs still have their separate strict-publication evidence. *)
    Dated_jsonl.append
      (Keeper_types_support.keeper_provider_input_store config keeper)
      (`Assoc [ "schema", `String "broken" ]);
    write config 8;
    check bool "malformed history does not alter the new exact parts" true
      (first.mf_parts = (read config 8).mf_parts);
    check_originals ())
;;

let test_new_owner_repairs_missing_corrupt_and_nonstrict_blobs () =
  with_workspace_env (fun _env sw config ->
    write config 7;
    let first = read config 7 in
    let store = Tool_blob_store.create ~base_path:config.base_path in
    let parts = Array.of_list first.mf_parts in
    let path index = blob_path store parts.(index).part_sha256 in
    let exact_contents =
      Array.init 3 (fun index ->
        match read_part config 7 index with
        | Ok content -> content.pc_text
        | Error error -> failf "%s" (Snapshot.read_error_to_string error))
    in
    Unix.unlink (path 0);
    Fs_compat.save_file (path 1) "corrupt provider message";
    ignore
      (Tool_blob_store.put store ~bytes:exact_contents.(2) ~mime:"application/json"
        : Tool_output.t);
    let ordinary_fd = Unix.openfile (path 2) [ Unix.O_RDONLY ] 0 in
    Eio.Switch.on_release sw (fun () -> Unix.close ordinary_fd);
    let ordinary_identity = Unix.fstat ordinary_fd in
    let other = "provider-input-repair-owner" in
    write_for config other 7;
    let repaired = read_for config other 7 in
    check bool "fresh owner retains all exact original parts" true
      (first.mf_parts = repaired.mf_parts);
    List.iter
      (fun (part : Snapshot.part) ->
        match Snapshot.read_part ~config ~keeper:other ~turn_ref:(turn_ref 7)
          ~index:part.part_index with
        | Error error -> failf "%s" (Snapshot.read_error_to_string error)
        | Ok content ->
          check string "damaged or missing bytes are restored exactly"
            exact_contents.(part.part_index) content.pc_text)
      repaired.mf_parts;
    let strict_identity = Unix.stat (path 2) in
    check bool "ordinary replacement cannot inherit strict publication" true
      (ordinary_identity.Unix.st_dev <> strict_identity.Unix.st_dev
       || ordinary_identity.Unix.st_ino <> strict_identity.Unix.st_ino))
;;

let test_reply_link_stays_with_its_turn () =
  with_workspace (fun config ->
    let node_id = "execution-node-final-provider-request" in
    write ~reply_request_node_id:node_id config 7;
    write config 8;
    let link ?include_reply_evidence manifest =
      match Snapshot.manifest_to_json ?include_reply_evidence manifest with
      | `Assoc fields -> List.assoc_opt "reply_request" fields
      | _ -> fail "expected provider-input manifest object"
    in
    let original = read config 7 in
    check bool "the default manifest keeps the original response shape" true
      (link original = None);
    check bool "opting in to the exact older turn identifies its reply request" true
      (link ~include_reply_evidence:true original = Some (`Assoc [ "node_id", `String node_id ]));
    check bool "an unbound newer snapshot does not claim a reply request" true
      (link ~include_reply_evidence:true (read config 8) = None);
    let prior_schema =
      match Snapshot.to_json original.mf_snapshot with
      | `Assoc fields ->
        `Assoc
          (( "schema", `String "masc.provider-input-snapshot.v1" )
           :: List.filter
                (fun (key, _) ->
                   not (List.mem key [ "schema"; "reply_request_node_id"; "reply_capture_id" ]))
                fields)
      | _ -> fail "expected durable provider-input snapshot object"
    in
    match Snapshot.of_json prior_schema with
    | Ok historical ->
      check (option string) "an older retained snapshot has no claimed reply request"
        None historical.reply_request_node_id
    | Error error -> failf "could not read an older provider-input snapshot: %s" error)
;;

let test_native_response_capture () =
  let module Acc = Keeper_run_tools_hook_accumulator in
  let module Requests = Keeper_turn_requests in
  with_workspace_env (fun env _sw config ->
    Time_compat.set_clock (Eio.Stdenv.clock env);
    let trace_id = "trace-provider-input" and runtime_id = "local" in
    let meta =
      match Masc_test_deps.meta_of_json_fixture
              (`Assoc [ "name", `String keeper; "trace_id", `String trace_id ]) with
      | Ok meta -> meta
      | Error detail -> fail detail
    in
    let tool_surface : Keeper_agent_tool_surface.tool_surface_metrics =
      { turn_lane = Lane_tool_optional; config_root = ""; runtime_config_path = None }
    in
    let acc = Acc.create ~meta ~tool_surface ~turn_started:(Mtime_clock.now ()) in
    let requests =
      Requests.create ~config ~keeper_name:keeper ~trace_id:meta.runtime.trace_id
        ~keeper_turn_id:7 ~accumulator:acc ~built_tools:[] ~agent_cell:(ref None)
    in
    let assembly =
      Keeper_context_assembly.assemble ~dynamic_context_partition:None
        ~existing_extra_system_context:None ~blocks:[]
      |> Keeper_context_assembly.with_system_observations ~base_text:"base" ~observations:[]
    in
    let attempt : Keeper_turn_driver.runtime_attempt =
      { routing_run_id = "route"; runtime_id; model = None; lane_attempt_index = 1
      ; checkpoint_owner = Masc_agent_core; supports_request_only_context = true
      ; retains_outside_in_history = false; tool_result_inline_ceiling_bytes = 1024
      ; tool_surface_enabled = false; usage_report = Each_agent_core_response }
    in
    let begin_attempt () = Requests.begin_attempt requests attempt in
    let check_link ?(profile = runtime_id) label expected =
      check bool label true
        (Requests.prompt_link requests ~runtime_profile:profile = expected)
    in
    let sent projected_messages =
      Requests.note_sent requests ~runtime_id ~body_bytes:wire.body_bytes
        ~serialized:(Some wire) ~projected_messages
    in
    let prepare () = sent (Some [ message ]) in
    let runtime_attempt = Some ("route", runtime_id, 1) in
    let reserve ?(attempt = runtime_attempt) turn =
      Acc.reserve_response_capture acc ~runtime_attempt:attempt ~turn
    in
    let absent label value = check bool label true (Option.is_none value) in
    begin_attempt ();
    let issued =
      Keeper_prompt_capture.write_with_receipt ~config ~keeper ~trace_id ~absolute_turn:7
        ~ordinary_memory_ids:None ~assembly
      |> Option.get
    in
    acc.issued_prompt_id <- Some issued;
    Acc.record_assembly acc ~prompt_blocks:[] assembly;
    let masc_root = Workspace.masc_dir config in
    let hooks =
      Keeper_hooks_agent_core.make_hooks ~config ~meta_ref:(ref meta)
        ~turn_ctx_cell:(Keeper_tool_call_log.create_turn_ctx_cell ())
        ~trace_id ~keeper_turn_id:7 ~current_runtime_attempt:(fun () -> runtime_attempt)
        ~current_attempt_usage:(fun () -> Some Keeper_hooks_agent_core_response.Agent_core_attempt)
        ~reserve_response_capture:(Acc.reserve_response_capture acc)
        ~trajectory_acc:(Trajectory.create_accumulator ~masc_root ~keeper_name:keeper ~trace_id ())
        ()
    in
    let previous_id =
      Snapshot.write_best_effort ~config ~keeper ~trace_id ~absolute_turn:6
        ~runtime_profile:runtime_id ~reply_request_node_id:(Some "previous-node")
        ~automatic_memory_digest:None ~wire ~system_prompt:"base" ~messages:[ message ] ~tools:[ tool ]
      |> Option.get
    in
    let module Cost = Keeper_hooks_agent_core_cost_events in
    let module Prefix = Keeper_request_prefix in
    let module Outcome = Keeper_cache_outcome in
    let module Reading = Keeper_cache_outcome_reading in
    let store = Cost_ledger.store_of_masc_root masc_root in
    let previous id projection =
      (Cost.assemble_cost_event_payload
        ~agent_name:keeper ~task_id:None ~trace_id ~keeper_turn_id:6 ~agent_core_turn_ordinal:0
        ~model:"fixture-model" ~input_tokens:180 ~output_tokens:5 ~cost_usd:None
        ~usage_projection:projection ~request_capture:(lazy (Prefix.unpaired id))
        ~runtime_attempt:("previous-route", runtime_id, 1) ()).payload
    in
    let previous_request id =
      previous id (Cost_ledger.Raw_observation Runtime_usage_scope.Per_request)
    in
    let settlement = previous previous_id Cost_ledger.Resolved_delta in
    Dated_jsonl.append store (previous_request previous_id);
    Dated_jsonl.append store settlement;
    sent (Some [ message; Agent_core.Types.text_message User "first round only" ]);
    let response : Agent_core.Types.api_response =
      { id = "response"; model = "fixture-model"; unreadable_tool_uses = []
      ; stop_reason = StopToolUse
      ; content = [ ToolUse { id = "call"; name = "masc_status"; input = `Assoc [] } ]
      ; telemetry = Some (Agent_core.Types.with_reported_cache_usage
          ~cache_creation_input_tokens:(Some 0) ~cache_read_input_tokens:(Some 150) None)
      ; usage = Some { input_tokens = 200; output_tokens = 7; cache_creation_input_tokens = 0
                     ; cache_read_input_tokens = 150; cost_usd = None } }
    in
    let after_turn = Option.get hooks.Agent_core.Hooks.after_turn in
    ignore (after_turn (Agent_core.Hooks.AfterTurn { turn = 0; response; tool_source_map = None }));
    let latest_row () =
      match Dated_jsonl.read_recent store 1 with
      | [ row ] -> row
      | rows -> failf "expected a raw observation, got %d" (List.length rows)
    in
    let first = latest_row () in
    (* The next request removes the original history. Its archive would
       yield a different answer if used for the first comparison. *)
    let final_wire = { wire with body_sha256 = String.make 64 'b' } in
    acc.current_turn <- 1;
    Acc.record_assembly acc ~prompt_blocks:[] assembly;
    Requests.note_sent requests ~runtime_id ~body_bytes:final_wire.body_bytes
      ~serialized:(Some final_wire)
      ~projected_messages:(Some [ Agent_core.Types.text_message User "final input" ]);
    (* A later preparation cannot rebind the already serialized request. *)
    acc.issued_prompt_id <- Some (Agent_core_sha256.digest_string "a different preparation");
    check_link "the turn follows the serialized input" (Prompt_capture_link.Prompt_receipt issued);
    check_link ~profile:"other" "cannot bind a different runtime" Prompt_capture_link.No_prompt_receipt;
    let final_response =
      (* Same compatibility counts, no wire-reported cache fields. *)
      { response with id = "final-response"; stop_reason = EndTurn
                    ; content = [ Text "done" ]; telemetry = None }
    in
    ignore (after_turn (Agent_core.Hooks.AfterTurn
      { turn = 1; response = final_response; tool_source_map = None }));
    let row = latest_row () in
    let fields = Result.get_ok (Keeper_hooks_agent_core_cost_events.request_cache_fields_of_json row) in
    check (option int) "a compatibility count alone cannot attest a read" None fields.cache_read_tokens;
    let reserved = match fields.request_capture with
      | Some capture -> Keeper_request_prefix.id capture
      | None -> fail "the response must name this serialization"
    in
    let lookup () =
      Snapshot.read_reply_manifest ~config ~keeper ~turn_ref:(turn_ref 7) ~id:reserved
    in
    check bool "a response alone cannot prove the archive exists" true (Result.is_error (lookup ()));
    Requests.note_reply requests ~runtime_id ~attempt:1 ~node_id:"request" ~provider_turn:1 ~wire:final_wire;
    let save () =
      match Requests.save_input requests (Some { runtime_id; lane_attempt = Some 1; provider_turn = 1 }) with
      | Captured id -> id
      | Unobserved | Storage_failed -> fail "expected the committed archive"
    in
    check bool "the matching reply claims exactly the raw row's identity" true
      (Keeper_reply_capture.equal_id reserved (save ()));
    check bool "the named archive now exists" true (Result.is_ok (lookup ()));
    let archived = Result.get_ok (lookup ()) in
    (match archived.mf_snapshot.prompt_link with
     | Prompt_receipt id ->
       check bool "a tool round keeps its original prompt" true (Agent_core_sha256.equal id issued)
     | No_prompt_receipt | Legacy_prompt_link -> fail "lost the issued preparation");
    let fields = Yojson.Safe.Util.to_assoc (Snapshot.to_json archived.mf_snapshot) in
    let altered xs = Snapshot.of_json (`Assoc xs) in
    let no_id = List.remove_assoc "prompt_capture_id" fields in
    List.iter (fun broken ->
        check bool "an invalid v6 link must not become legacy evidence" true
          (Result.is_error (altered broken)))
      [no_id; ("prompt_capture_id", `String "bad") :: no_id; ("prompt_capture_id", `Null) :: fields];
    let missing = Result.get_ok (altered (("prompt_capture_id", `Null) :: no_id)) in
    let no_receipt = Snapshot.manifest_to_json ~include_prompt_link:true
        {archived with mf_snapshot = missing} in
    check bool "a failed write is explicitly unlinked" true
      (List.assoc_opt "prompt_capture_id" (Yojson.Safe.Util.to_assoc no_receipt) = Some `Null);
    let first_change (reading : Reading.reading) =
      match reading.outcome with
      | First_request { request; earlier = Earlier { prefix; _ }; _ } ->
        check (option int) "independent first-response usage" (Some 150) request.cache_read_tokens;
        prefix
      | First_request { earlier = No_earlier_request _; _ } | Turn_not_in_ledger
      | Ledger_row_unreadable _ | Not_per_request _ -> fail "expected the two requests"
    in
    let actual =
      Outcome.read ~config ~keeper ~turn_ref:(turn_ref 7) ~born_at:(Time_compat.now () -. 86_400.)
      |> Result.get_ok
    in
    let expected =
      Reading.Compared { system_changed = false; tools_changed = true
                       ; messages = Message_list_change.Appended { kept = 1; added = 1 } }
    in
    check bool "first input compared despite a different final archive" true
      (first_change actual = expected);
    let observe ~snapshot ~prior first =
      let walked =
        List.fold_left (fun acc entry -> Outcome.visit acc (Dated_jsonl.Parsed entry))
          (Outcome.start ~keeper ~turn_ref:(turn_ref 7))
          [ row; first; settlement; previous_request prior ]
      in
      first_change (Outcome.reading_of_walk walked ~snapshot)
    in
    check bool "direct proof requires no further archive read" true
      (observe ~snapshot:(fun _ -> fail "unexpected archive read") ~prior:previous_id first = expected);
    let unbound label prior first =
      match observe ~snapshot:(fun _ -> Error "no archive") ~prior first with
      | Not_compared _ -> ()
      | Compared _ -> fail label
    in
    unbound "an unrelated earlier request cannot inherit the comparison"
      (Keeper_reply_capture.mint_id ()) first;
    let replace key value = function
      | `Assoc fields -> `Assoc ((key, value) :: List.remove_assoc key fields)
      | _ -> fail "expected a raw row"
    in
    unbound "another first response cannot borrow this comparison" previous_id
      (replace "request_capture_id" (Keeper_reply_capture.id_to_json reserved) first);
    let proof = Yojson.Safe.Util.member "request_prefix_change" first in
    let mismatched key value =
      unbound ("another " ^ key ^ " cannot inherit a comparison") previous_id
        (replace "request_prefix_change" (replace key value proof) first)
    in
    mismatched "runtime_id" (`String "another-runtime");
    mismatched "earlier_turn" (Ids.Turn_ref.to_yojson (turn_ref 5));
    mismatched "current_turn" (Ids.Turn_ref.to_yojson (turn_ref 8));
    let bad_change = `Assoc [ "kind", `String "appended"; "kept", `Int 1; "kept", `Int 2; "added", `Int 1 ] in
    unbound "a duplicate message count is not a measured change" previous_id
      (replace "request_prefix_change" (replace "messages" bad_change proof) first);
    check bool "an append cannot reuse a committed identity" false
      (Keeper_reply_capture.equal_id reserved (save ()));
    acc.current_turn <- 0;
    prepare ();
    absent "another provider round cannot claim the request" (reserve 1);
    absent "a mismatch consumes the pending observation" (reserve 0);
    prepare ();
    absent "same runtime after rerouting" (reserve ~attempt:(Some ("retry", runtime_id, 1)) 0);
    prepare ();
    begin_attempt ();
    absent "the next attempt cannot inherit a capture" (reserve 0);
    absent "the next attempt cannot inherit the prompt receipt" acc.issued_prompt_id;
    prepare ();
    sent None;
    absent "unavailable input cannot leave the prior capture behind" (reserve 0);
    prepare ();
    Acc.record_assembly acc ~prompt_blocks:[] assembly;
    absent "a new assembly clears the previous serialization" (reserve 0);
    check_link "a prior attempt cannot supply the turn" Prompt_capture_link.No_prompt_receipt;
    Requests.begin_attempt requests
      { attempt with checkpoint_owner = Official_client; usage_report = Client_usage_stream };
    acc.issued_prompt_id <- Some issued;
    check_link "a draft is not a handoff" Prompt_capture_link.No_prompt_receipt;
    Requests.note_handed_to_client requests ~runtime_id ~tools:[]
      ~transmitted:Keeper_official_client_host.Held_by_client_session;
    acc.issued_prompt_id <- None;
    check_link "the client handoff freezes its preparation" (Prompt_capture_link.Prompt_receipt issued);
    Requests.note_handed_to_client requests ~runtime_id ~tools:[]
      ~transmitted:Keeper_official_client_host.Held_by_client_session;
    check_link "an unsaved preparation cannot inherit one" Prompt_capture_link.No_prompt_receipt)
;;

let test_reply_capture_selects_the_original_append () =
  with_workspace (fun config ->
    let node_id = "provider-request-3" in
    let capture prompt rows =
      let wire =
        { wire with message_rows = Some
          (Wire.Grouped { input_message_count = 1; source_indices_by_wire_row = rows }) }
      in
      match
        Snapshot.write_best_effort ~config ~keeper ~trace_id:"trace-provider-input"
          ~absolute_turn:7 ~runtime_profile:"local" ~reply_request_node_id:(Some node_id)
          ~automatic_memory_digest:None
          ~wire ~system_prompt:prompt ~messages:[ message ] ~tools:[]
      with
      | Some id -> id
      | None -> fail "the bound snapshot was not archived"
    in
    let read_exact ~turn id =
      Snapshot.read_reply_manifest ~config ~keeper ~turn_ref:(turn_ref turn) ~id
    in
    let reserved, reservation = Snapshot.reserve wire in
    let write_reserved wire =
      Snapshot.write_with_reservation (Some reservation)
        ~config ~keeper ~trace_id:"trace-provider-input" ~absolute_turn:6
        ~runtime_profile:"local" ~reply_request_node_id:(Some node_id)
        ~automatic_memory_digest:None ~wire ~system_prompt:"same" ~messages:[ message ] ~tools:[]
      |> Option.get
    in
    let copy = Wire.observation_of_yojson (Wire.observation_to_yojson wire) |> Result.get_ok in
    check bool "identical bytes on another serialization cannot claim the reservation" false
      (Keeper_reply_capture.equal_id reserved (write_reserved copy));
    check bool "the original observation can claim its reservation" true
      (Keeper_reply_capture.equal_id reserved (write_reserved wire));
    check bool "the same reservation cannot be used twice" false
      (Keeper_reply_capture.equal_id reserved (write_reserved wire));
    let first = capture "first reply input" [ [ 0 ] ] in
    write config 6;
    let retry = capture "retry input" [ [] ] in
    check bool "an identical provider receipt cannot reuse the archive id" false
      (Keeper_reply_capture.equal_id first retry);
    check bool "the turn-level reader still points to the newest capture" true
      (Option.exists (Keeper_reply_capture.equal_id retry) (read config 7).mf_snapshot.reply_capture_id);
    check bool "malformed positions do not taint the retry's retained input" true
      (Option.is_none (Snapshot.read_reply_message_rows ~config (read config 7)));
    let first_manifest =
      match read_exact ~turn:7 first with
      | Ok manifest -> manifest
      | Error error -> failf "exact read: %s" (Snapshot.read_error_to_string error)
    in
    check bool "the base snapshot remains readable without supplemental evidence" true
      (Option.is_none first_manifest.mf_snapshot.wire.message_rows);
    check bool "durable positions remain attached to the original reply" true
      (match Snapshot.read_reply_message_rows ~config first_manifest with
       | Some (Wire.Grouped rows) -> rows.source_indices_by_wire_row = [ [ 0 ] ]
       | Some (Wire.Chat _) | None -> false);
    let first_input =
      match Snapshot.read_manifest_part ~config ~keeper ~turn_ref:(turn_ref 7) ~index:0 first_manifest with
      | Ok part -> part.pc_text
      | Error error -> failf "exact part: %s" (Snapshot.read_error_to_string error)
    in
    check string "the first delivered reply still points to the original input"
      "first reply input" first_input;
    let supplement = Keeper_types_support.keeper_provider_input_message_rows_store config keeper in
    Dated_jsonl.append_at supplement ~ts:first_manifest.mf_snapshot.captured_at
      (`Assoc
         [ "reply_capture_id", Keeper_reply_capture.id_to_json first
         ; "body_sha256", `String (String.make 64 'b')
         ; "message_rows", `Assoc
             [ "input_message_count", `Int 1
             ; "source_indices_by_wire_row", `List [ `List [ `Int 0 ] ] ]
         ]);
    check bool "a mismatched supplement leaves the exact archive readable" true
      (Result.is_ok (read_exact ~turn:7 first)
       && Option.is_none (Snapshot.read_reply_message_rows ~config first_manifest));
    check bool "a capture cannot authorize another turn or a missing capture" true
      (Result.is_error (read_exact ~turn:6 first)
       && Result.is_error (read_exact ~turn:7 (Keeper_reply_capture.mint_id ()))))
;;

let test_automatic_digest_requires_the_fresh_carrier_and_bound_reply () =
  with_workspace (fun config ->
    let outside_text = "remember exact fact" in
    let digest = Agent_core.Checkpoint_objects.digest_of_bytes "ordinary snapshot" in
    let fact : Keeper_memory_os_recall.ordinary_fact =
      { memory_id = "sha256:" ^ String.make 64 'a'
      ; fact_version = "sha256:" ^ String.make 64 'b'
      }
    in
    let source : Keeper_memory_os_recall.ordinary_digest_proof =
      { snapshot_revision = 4; snapshot_digest = (fun () -> digest); facts = [ fact ] }
    in
    let module Layers = Keeper_context_layers in
    let partition = Layers.assemble_prepared ~content_of:(function
      | Fleet_messages ->
        Some (Layers.prepare_rows ~head:"fleet\n" ~rows:[ "[message a] fleet: news\n" ] ~tail:"\n")
      | _ -> None) in
    let assembly = Keeper_context_assembly.assemble ~dynamic_context_partition:(Some partition)
        ~existing_extra_system_context:None
        ~blocks:[ Memory_os_recall, outside_text; Dynamic_context, Layers.text partition ] in
    let issued = Option.get (snd (Keeper_context_assembly.split_outside_context assembly)) in
    let fresh = { message with origin = Outside_context; content = [ Text issued ] } in
    let first, seen = Keeper_fleet_context.project ~assembly [ fresh ] in
    let stamped = List.hd first in
    let retained = { stamped with origin = Historical_system_context
      ; metadata = Llm_provider.Message_origin_lowering.mark_historical_outside_context
          stamped.metadata } in
    let second, reduced = Keeper_fleet_context.project ~assembly [ retained; fresh ] in
    let bound fleet_context messages =
      Option.is_some (Snapshot.bind_ordinary_digest ?fleet_context ~outside_text:issued source messages)
    in
    check bool "ordinary recall remains bound on first and reduced fleet requests" true
      (bound seen first && bound reduced second);
    check bool "neither a previous projection nor changed text binds that recall" false
      (bound seen second || bound reduced first ||
       bound reduced [ { fresh with content = [ Text "edited" ] } ]);
    let bind = Snapshot.bind_ordinary_digest ~outside_text source in
    let outside = { message with origin = Outside_context } in
    let historical = { outside with origin = Historical_system_context } in
    let anchor = { outside with metadata = [ "masc.compaction_anchor.v2", `Bool true ] } in
    let changed = { outside with content = [ Text (outside_text ^ "\nmore") ] } in
    check bool "same user content, history and anchors cannot prove fresh inclusion" true
      (Option.is_none (bind [ message; historical; anchor ])
       && Option.is_none (bind [ outside; message ]));
    check bool "changed or duplicated fresh carriers are ambiguous" true
      (Option.is_none (bind [ changed ]) && Option.is_none (bind [ outside; outside ]));
    let messages = [ message; historical; outside ] in
    let carrier = bind messages in
    check bool "the exact, unique fresh carrier binds" true (Option.is_some carrier);
    let write ?(wire = wire) absolute_turn reply_request_node_id =
      ignore (Snapshot.write_best_effort ~config ~keeper ~trace_id:"trace-provider-input"
        ~absolute_turn ~runtime_profile:"local" ~reply_request_node_id ~wire
        ~automatic_memory_digest:carrier ~system_prompt:"fixture system prompt"
        ~messages ~tools:[])
    in
    write 1 None;
    write 2 (Some "native-reply");
    check bool "serialization observation alone publishes no digest" true
      (Option.is_none (read config 1).mf_snapshot.automatic_memory_digest);
    let with_rows source_indices_by_wire_row =
      {wire with message_rows = Some (Wire.Grouped {input_message_count = 3; source_indices_by_wire_row})} in
    write ~wire:(with_rows [[0; 1]]) 3 (Some "omitted-context");
    write ~wire:(with_rows [[0]; [1; 2]]) 4 (Some "merged-context");
    check bool "the serialized body omitted the digest's message" true
      (Option.is_none (read config 3).mf_snapshot.automatic_memory_digest);
    check bool "a merged row retains its source occurrence" true
      (Option.is_some (read config 4).mf_snapshot.automatic_memory_digest);
    let chat source_by_row =
      { wire with http_codec = "openai-chat"
      ; message_rows = Some (Wire.Chat { history_length = 3; system_prefix = true; source_by_row }) }
    in
    write ~wire:(chat [ 0 ]) 5 (Some "chat-omission");
    write ~wire:(chat [ 0; 2; 2 ]) 6 (Some "chat-repeated-nontool");
    write ~wire:(chat [ 0; 2; 1 ]) 7 (Some "chat-reordered");
    write ~wire:(chat [ 0; 2; 3 ]) 8 (Some "chat-outside");
    check bool "the request omitted this carrier" true
      (Snapshot.reply_omits_messages ~config (read config 5) ~parts:[3]);
    List.iter (fun turn ->
      let other = read config turn in
      check bool "an omitted or malformed chat position has no automatic digest" true
        (Option.is_none other.mf_snapshot.automatic_memory_digest);
      if turn <> 5 then
        check bool "invalid Chat data cannot label the archive omitted" false
          (Snapshot.reply_omits_messages ~config other ~parts:[1])) [5; 6; 7; 8];
    let manifest = read config 2 in
    let wrong_origin = {manifest.mf_snapshot with messages =
      List.map (fun (row : Snapshot.message) -> {row with msg_origin = Some Conversation})
        manifest.mf_snapshot.messages} in
    check bool "another origin cannot own the digest" true
      (Result.is_error (Snapshot.of_json (Snapshot.to_json wrong_origin)));
    let evidence =
      match manifest.mf_snapshot.automatic_memory_digest with
      | None -> fail "bound digest missing"
      | Some evidence -> evidence
    in
    check int "third projected message carried the digest" 2 evidence.captured_message_index;
    check bool "authoritative snapshot identity and facts round trip" true
      (evidence.snapshot_sha256 = digest && evidence.facts = [ fact ]);
    let summary include_reply_evidence =
      match Snapshot.manifest_to_json ~include_reply_evidence manifest with
      | `Assoc fields -> List.assoc_opt "automatic_memory_digest" fields
      | _ -> fail "expected provider-input manifest object"
    in
    check bool "default manifest keeps its original response shape" true
      (Option.is_none (summary false));
    check bool "the public digest links to the exact retained part" true
      (summary true = Some (`Assoc
        [ "part_index", `Int 3
        ; "snapshot_revision", `Int 4
        ; "facts", `List [ `Assoc
            [ "memory_id", `String fact.memory_id; "fact_version", `String fact.fact_version ] ]
        ])))
;;

(* Read the serializer's actual final body and the separately retained
   evidence through a bound reply. The duplicate text deliberately cannot
   identify an occurrence. One Tool row becomes two request messages. *)
let test_chat_memory_after_split_tools () =
  let module M = Llm_provider.Types in
  let module Common = Llm_provider.Complete_common in
  let text = "the same text" in
  let call id = M.ToolUse { id; name = "read"; input = `Assoc [] } in
  let result tool_use_id =
    M.ToolResult { tool_use_id; content = text; outcome = Tool_succeeded
                 ; json = None; content_blocks = None }
  in
  let messages =
    [ M.user_msg text
    ; M.make_message ~role:User ~origin:Historical_system_context [ Text text ]
    ; M.make_message ~role:Assistant []
    ; M.make_message ~role:Assistant [ call "a"; call "b" ]
    ; M.make_message ~role:Tool [ result "a"; result "b" ]
    ; M.make_message ~role:User []
    ; M.make_message ~role:User ~origin:Outside_context [ Text text ]
    ]
  in
  let fact : Keeper_memory_os_recall.ordinary_fact =
    { memory_id = "sha256:" ^ String.make 64 'c'; fact_version = "sha256:" ^ String.make 64 'd' }
  in
  let source : Keeper_memory_os_recall.ordinary_digest_proof =
    { snapshot_revision = 4
    ; snapshot_digest = (fun () -> Agent_core.Checkpoint_objects.digest_of_bytes text)
    ; facts = [ fact ]
    }
  in
  let automatic_memory_digest = Snapshot.bind_ordinary_digest ~outside_text:text source messages in
  with_workspace (fun config ->
    let check_request absolute_turn (kind, model_id, stream) =
      let provider =
        Llm_provider.Provider_config.make ~kind ~model_id ~system_prompt:"instructions"
          ~base_url:"https://fixture.invalid" ~request_path:"/v1/chat/completions" ()
      in
      let request =
        Common.serialize_http_request ~stream ~config:provider ~messages ~tools:[]
        |> Result.get_ok
      in
      let observed =
        Common.serialization_observation ~capture_id:None ~config:provider ~stream request
      in
      let rows = Yojson.Safe.Util.(Yojson.Safe.from_string request.body |> member "messages" |> to_list) in
      let field key json = Yojson.Safe.Util.(member key json |> to_string) in
      check (list string) "actual wire roles"
        ["system"; "user"; "assistant"; "tool"; "tool"; "user"] (List.map (field "role") rows);
      check string "first result" "a" (field "tool_call_id" (List.nth rows 3));
      check string "second result" "b" (field "tool_call_id" (List.nth rows 4));
      check string "fresh content" text (field "content" (List.nth rows 5));
      let capture =
        Snapshot.write_best_effort ~config ~keeper ~trace_id:"trace-provider-input"
          ~absolute_turn ~runtime_profile:"local" ~reply_request_node_id:(Some "chat-node")
          ~automatic_memory_digest ~wire:observed ~system_prompt:"instructions" ~messages ~tools:[]
        |> Option.get
      in
      let manifest = Snapshot.read_reply_manifest ~config ~keeper ~turn_ref:(turn_ref absolute_turn)
          ~id:capture |> Result.get_ok in
      let layout = Snapshot.read_reply_message_rows ~config manifest |> Option.get in
      check bool "row map survives storage and belongs to this exact request"
        true (Some layout = observed.message_rows);
      check bool "the missing historical occurrence has no position" true
        (Snapshot.reply_omits_messages ~config manifest ~parts:[2]);
      check bool "the new context and split results have positions" false
        (Snapshot.reply_omits_messages ~config manifest ~parts:[5;7]);
      let json = Snapshot.manifest_to_json ~include_reply_evidence:true ~wire_message_rows:layout manifest in
      let open Yojson.Safe.Util in
      let mapping = member "wire_message_rows" json |> member "chat" in
      check bool "prompt precedes the first source" true (member "system_prefix" mapping |> to_bool);
      check (list int) "two tool rows before the fresh outside context" [0;3;4;4;6]
        (member "source_by_row" mapping |> to_list |> List.map to_int);
      check int "digest stays on archived part 7" 7
        (member "automatic_memory_digest" json |> member "part_index" |> to_int)
    in
    List.iteri (fun i case -> check_request (i+1) case)
      [ Llm_provider.Provider_config.OpenAI_compat, "gpt-4", false
      ; OpenAI_compat, "gpt-4", true
      ; Glm, "glm-5", false
      ; Glm, "glm-5", true ])
;;

let test_wrong_turn_is_not_substituted () =
  with_workspace (fun config ->
    write config 7;
    let missing = Ids.Turn_ref.make ~trace_id:"trace-provider-input" ~absolute_turn:8 in
    match Snapshot.read_manifest ~config ~keeper ~turn_ref:missing with
    | Error (Snapshot.Snapshot_not_found actual) ->
      check string
        "missing turn"
        (Ids.Turn_ref.to_string missing)
        (Ids.Turn_ref.to_string actual)
    | Error error ->
      failf "expected Snapshot_not_found, got %s" (Snapshot.read_error_to_string error)
    | Ok _ -> fail "a different turn snapshot was substituted")
;;

(* The scan reads the store newest first. A live store is 79-231 MB of
   snapshots, and reading past the turn asked for decodes every one of them to
   answer a question the order already settles. The unreadable oldest row is
   the proof: a scan that reaches it reports that row instead of the missing
   turn. *)
let test_a_scan_stops_at_an_older_turn_of_the_same_trace () =
  with_workspace (fun config ->
    let store = Keeper_types_support.keeper_provider_input_store config keeper in
    Dated_jsonl.append store (`Assoc [ "schema", `String "broken" ]);
    write config 5;
    write config 6;
    let missing = Ids.Turn_ref.make ~trace_id:"trace-provider-input" ~absolute_turn:9 in
    (match Snapshot.read_manifest ~config ~keeper ~turn_ref:missing with
     | Error (Snapshot.Snapshot_not_found actual) ->
       check string
         "the turn asked for is the one reported missing"
         (Ids.Turn_ref.to_string missing)
         (Ids.Turn_ref.to_string actual)
     | Error error ->
       failf
         "the scan read past the newest turn: %s"
         (Snapshot.read_error_to_string error)
     | Ok _ -> fail "a different turn snapshot was substituted");
    ignore (read config 5))
;;

(* Another trace's turn numbers say nothing about this trace's, so a lower
   turn under a different trace must not end the scan. *)
let test_another_trace_does_not_end_the_scan () =
  with_workspace (fun config ->
    write config 5;
    ignore (Snapshot.write_best_effort
      ~config
      ~keeper
      ~trace_id:"trace-provider-input-restarted"
      ~absolute_turn:1
      ~runtime_profile:"local"
      ~reply_request_node_id:None
      ~automatic_memory_digest:None
      ~wire
      ~system_prompt:"exact system prompt"
      ~messages:[ message ]
      ~tools:[ tool ]);
    let wanted = Ids.Turn_ref.make ~trace_id:"trace-provider-input" ~absolute_turn:5 in
    match Snapshot.read_manifest ~config ~keeper ~turn_ref:wanted with
    | Ok manifest ->
      check string
        "the older trace's turn is still found"
        (Ids.Turn_ref.to_string wanted)
        (Ids.Turn_ref.to_string manifest.mf_snapshot.turn_ref)
    | Error error ->
      failf "the scan stopped too early: %s" (Snapshot.read_error_to_string error))
;;

(* A snapshot message blob names its media by reference, and blob retention
   does not read message blobs. The row lists the references, so an image
   named by a retained snapshot alone survives two deleting sweeps. *)
let test_a_snapshot_keeps_its_history_media_live () =
  with_workspace (fun config ->
    let base_path = config.Workspace.base_path in
    let media_store = Tool_blob_media_store.of_base_path ~base_path in
    let raw = "provider input image" in
    let stored =
      match media_store.put ~media_type:"image/png" ~raw with
      | Ok stored -> stored
      | Error error -> failf "put: %s" (Agent_core.Error.to_string (Agent_core.Error.Media error))
    in
    let image_message =
      Agent_core.Types.user_msg_blocks
        [ Agent_core.Types.Image
            { media_type = "image/png"; source = Agent_core.Types.Stored stored }
        ]
    in
    ignore (Snapshot.write_best_effort ~config ~keeper ~trace_id:"trace-provider-input"
      ~absolute_turn:1 ~runtime_profile:"local" ~reply_request_node_id:None
      ~automatic_memory_digest:None
      ~wire ~system_prompt:"" ~messages:[ image_message ] ~tools:[]);
    let manifest = read_for config keeper 1 in
    (match manifest.Snapshot.mf_snapshot.messages with
     | [ { Snapshot.msg_media = [ ("image/png", listed) ]; _ } ] ->
       check bool "the row lists the stored image" true (listed = stored)
     | _ -> fail "the snapshot row must list the message's stored media");
    let report, _swept =
      Tool_result_sweep.sweep_ok ~base_path ~scope:Server_tool_blob_scope.scope
    in
    check (list string) "every fixture store is classified" [] report.unclassified;
    check bool "the snapshot image survives" true (media_store.get stored = Ok raw))
;;

let test_message_payload_matches_the_serialised_message () =
  let bytes =
    Keeper_context_core_message_json.message_to_json message |> Yojson.Safe.to_string
  in
  let payload = Snapshot.message_payload message in
  check string "bytes are the serialised message" bytes (Snapshot.payload_bytes payload);
  check
    string
    "digest is the sha256 of those bytes"
    (Agent_core_sha256.hex bytes)
    (Agent_core_sha256.to_hex (Snapshot.payload_sha256 payload))
;;

let test_read_archived_world_recall () =
  with_workspace (fun config ->
    let text = "host recall carried the tested World entries" in
    let carrier = Agent_core.Agent_turn.make_system_context_message text in
    let historical = { carrier with origin = Historical_system_context } in
    let fact : Snapshot.captured_world_fact =
      { fact_id = "wf-312d13c497fc3faf7a663bac"; claim = "Retained World claim"; revision = 2
      ; updated_seq = 4; selection_use = Some Snapshot.For_comparison } in
    let outside = { message with origin = Outside_context } in
    let messages = [ message; historical; outside; carrier ] in
    let source : Keeper_memory_os_recall.ordinary_digest_proof =
      { snapshot_revision = 4
      ; snapshot_digest = (fun () -> Agent_core.Checkpoint_objects.digest_of_bytes "ordinary")
      ; facts = [ { memory_id = "sha256:" ^ String.make 64 'a'
                  ; fact_version = "sha256:" ^ String.make 64 'b' } ] }
    in
    let digest = Snapshot.bind_ordinary_digest ~outside_text:"remember exact fact" source messages in
    let write absolute_turn reply_request_node_id =
      ignore (Snapshot.write_best_effort ~config ~keeper ~trace_id:"trace-provider-input"
        ~absolute_turn ~runtime_profile:"local" ~reply_request_node_id
        ~automatic_memory_digest:digest ~wire
        ~system_prompt:"fixture system prompt" ~messages ~tools:[])
    in
    write 1 None;
    write 2 (Some "native-world-recall-reply");
    check bool "serialization without a reply publishes no selection" true
      (Option.is_none (read config 1).mf_snapshot.automatic_world_recall);
    let manifest = read config 2 in
    let archived : Snapshot.t =
      { manifest.mf_snapshot with
        automatic_world_recall = Some {world_message_index = 3; world_facts = [fact]} }
    in
    let stored = match Snapshot.of_json (Snapshot.to_json archived) with
      | Ok snapshot -> snapshot
      | Error error -> fail error in
    let manifest = { manifest with mf_snapshot = stored } in
    let open Yojson.Safe.Util in
    check bool "the private reply manifest contains exact identifiers and versions only" true
      (member "automatic_world_recall" (Snapshot.manifest_to_json ~include_reply_evidence:true manifest)
       = `Assoc
           [ "part_index", `Int 4
           ; "facts", `List [`Assoc ["fact_id", `String fact.fact_id; "revision", `Int 2; "updated_seq", `Int 4]]
           ]);
    check bool "no evidence marker in a generic input manifest" true
      (member "automatic_world_recall" (Snapshot.manifest_to_json manifest) = `Null);
    check bool "ordinary digest still names the separate Outside-context part" true
      (Option.map (fun (digest : Snapshot.ordinary_digest) -> digest.captured_message_index)
         manifest.mf_snapshot.automatic_memory_digest = Some 2);
    (match manifest.mf_snapshot.automatic_world_recall with
     | Some { world_message_index = 3; world_facts = [ got ] } ->
       check bool "the stored fact keeps its captured wording and selection use" true (got = fact)
     | Some _ | None -> fail "World facts did not round-trip with their part");
    let snapshot_fields = Snapshot.to_json manifest.mf_snapshot |> to_assoc in
    let recall_fields = List.assoc "automatic_world_recall" snapshot_fields |> to_assoc in
    let fact_fields =
      match List.assoc "facts" recall_fields with
      | `List [ `Assoc fields ] -> fields
      | _ -> fail "expected one stored recall fact"
    in
    let with_facts fields =
      let recall = `Assoc (("facts", `List [ `Assoc fields ]) :: List.remove_assoc "facts" recall_fields) in
      ("automatic_world_recall", recall) :: List.remove_assoc "automatic_world_recall" snapshot_fields
    in
    check bool "the private stored fact serializes the typed use" true
      (List.assoc_opt "selection_use" fact_fields = Some (`String "comparison"));
    let absent = List.remove_assoc "selection_use" fact_fields in
    let invalid = ("selection_use", `String "inspect_source") :: absent in
    check bool "an undeliverable selector decision is rejected" true
      (Result.is_error (Snapshot.of_json (`Assoc (with_facts invalid))));
    let historical =
      ("schema", `String "masc.provider-input-snapshot.v4")
      :: List.remove_assoc "schema" (List.remove_assoc "reply_capture_id" (with_facts absent))
    in
    match Snapshot.of_json (`Assoc historical) with
    | Ok { automatic_world_recall = Some { world_facts = [ got ]; _ }; _ } ->
      check bool "a historical capture preserves the fact without inventing a use" true
        (got = { fact with selection_use = None })
    | Error _ | Ok _ -> fail "historical World recall did not decode")
;;

let () =
  Random.self_init ();
  Alcotest.run
    "keeper provider input snapshot"
    [ ( "round trip"
      , [ test_case "exact turn lists and reads every part" `Quick test_exact_turn_round_trip
        ; test_case "the manifest writes wire.phase as a string" `Quick
            test_manifest_wire_is_public_json
        ; test_case "snapshot field sets reject missing, unknown and duplicate keys" `Quick
            test_exact_snapshot_field_sets
        ; test_case
            "shared pool and nested worker preserve exact parts"
            `Quick
            test_shared_pool_and_nested_worker_round_trip
        ; test_case "a snapshot keeps its history media live" `Quick
          test_a_snapshot_keeps_its_history_media_live
        ; test_case "automatic digest belongs to an exact fresh reply carrier" `Quick
            test_automatic_digest_requires_the_fresh_carrier_and_bound_reply
        ; test_case "Chat and GLM keep the exact memory carrier after split results"
            `Quick test_chat_memory_after_split_tools
        ; test_case "archived World recall preserves its carrier and identifiers" `Quick
            test_read_archived_world_recall
        ; test_case "the list reads no blob" `Quick test_the_list_reads_no_blob
        ; test_case
            "a part the row does not list is refused"
            `Quick
            test_a_part_the_row_does_not_list_is_refused
        ; test_case
            "repeated history is content-deduplicated"
            `Quick
            test_repeated_history_is_content_deduplicated
        ; test_case
            "malformed latest snapshot is not reused"
            `Quick
            test_malformed_latest_snapshot_is_not_used_for_reuse
        ; test_case
            "new owners and malformed history reuse verified physical blobs"
            `Quick
            test_new_owner_and_malformed_history_reuse_verified_blobs
        ; test_case
            "new owners repair missing, corrupt and non-strict blobs"
            `Quick
            test_new_owner_repairs_missing_corrupt_and_nonstrict_blobs
        ; test_case
            "a message payload is the serialised message and its digest"
            `Quick
            test_message_payload_matches_the_serialised_message
        ] )
    ; ( "turn boundary"
      , [ test_case
            "a reply link remains attached to its exact turn"
            `Quick
            test_reply_link_stays_with_its_turn
        ; test_case "only the native response binds its input archive" `Quick
            test_native_response_capture
        ; test_case "a same-turn retry cannot replace the delivered reply's capture"
            `Quick test_reply_capture_selects_the_original_append
        ; test_case
            "a missing turn is not substituted"
            `Quick
            test_wrong_turn_is_not_substituted
        ; test_case
            "a scan stops at an older turn of the same trace"
            `Quick
            test_a_scan_stops_at_an_older_turn_of_the_same_trace
        ; test_case
            "another trace's turn does not end the scan"
            `Quick
            test_another_trace_does_not_end_the_scan
        ] )
    ]
;;
