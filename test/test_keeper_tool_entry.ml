(** A Keeper tool call puts the writers its result may bring in on the
    session record before it runs, and does not run when they cannot be
    recorded (RFC a-turn-that-read-others-text-asks-before-acting-outward
    §3.3). *)

open Alcotest
module Runtime = Masc.Keeper_tool_runtime
module Record = Masc.Keeper_session_record
module L = Outside_text_laws

let trace = "tool-entry-trace"

let with_runtime f =
  let base_path = Filename.temp_dir "tool-entry-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       Masc_test_deps.with_workspace base_path
       @@ fun () ->
       Eio_main.run
       @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Masc_test_deps.init_unified_tool_registry ();
       let meta =
         match
           Masc_test_deps.meta_of_json_fixture
             (`Assoc [ "name", `String "tool-entry"; "trace_id", `String trace ])
         with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       let config = Masc.Workspace.default_config base_path in
       let ctx : Runtime.context =
         { config
         ; meta
         ; publication_recovery =
             { provider = Masc.Keeper_publication_recovery_availability.non_runtime_provider
             ; keeper_name = meta.name
             }
         ; ctx_work = Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"fixture"
         ; turn_sandbox_factory = None
         ; sw = None
         ; clock = None
         ; proc_mgr = None
         ; net = None
         ; mcp_session_id = None
         ; continuation_channel = None
         ; principal = None
         ; gate_context = None
         ; turn_ref = None
         ; gate_grant = None
         ; tool_use_id = None
         ; trace_id = None
         ; source_context = None
         ; execution_scope = None
         ; result_projection = None
         ; capability_surface = Masc_test_deps.keeper_capability_surface ()
         }
       in
       let session_dir = Filename.concat (Masc.Keeper_fs.session_store_path config) trace in
       f ctx session_dir)
;;

(* Its writers are known before the call ({!Masc.Keeper_tool_effect.of_call}):
   a constitution keeps no writer, so they are [{Unknown}]. *)
let constitution_read ctx =
  let descriptor =
    match Runtime.descriptor_for_internal "keeper_constitution_read" with
    | Some descriptor -> descriptor
    | None -> fail "constitution read descriptor missing"
  in
  Runtime.handle ctx ~descriptor ~args:(`Assoc [])
;;

let start session_dir =
  match Record.append ~session_dir Record.Started with
  | Ok () -> ()
  | Error detail -> fail detail
;;

let lines session_dir =
  match Record.read_lines ~session_dir with
  | Ok lines -> List.length lines
  | Error detail -> fail detail
;;

(* The call ran past the record: whatever the handler answered, it was not
   the record's refusal. *)
let ran_past_the_record what = function
  | None -> fail "the call reached no handler"
  | Some (result : Masc.Keeper_tool_execution.t) ->
    (match result.data with
     | Some (`Assoc fields) ->
       (match List.assoc_opt "error" fields with
        | Some (`String "session_record_unwritten") -> fail what
        | Some (_ : Yojson.Safe.t) | None -> ())
     | Some (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) | None -> ())
;;

let test_writers_recorded_before_the_call () =
  with_runtime
  @@ fun ctx session_dir ->
  start session_dir;
  ran_past_the_record "a recorded call was refused" (constitution_read ctx);
  match Record.record ~session_dir with
  | L.Recorded [ L.Unknown_writer ] -> ()
  | L.Recorded (_ : Masc.Outside_text_writer.identity list) ->
    fail "the record holds other writers than the call's"
  | L.Unrecorded -> fail "the record did not read"
;;

let test_unrecorded_session_gets_no_line () =
  with_runtime
  @@ fun ctx session_dir ->
  ran_past_the_record "an unrecorded session refused the call" (constitution_read ctx);
  check int "no line before a start" 0 (lines session_dir)
;;

(* A directory where the session lock file goes: the lock cannot be taken on
   any platform, the root user included. *)
let block_session_lock session_dir =
  let lock_path =
    Filename.concat
      (Unix.realpath (Filename.dirname session_dir))
      (Filename.basename session_dir ^ ".checkpoint.lock")
  in
  if Sys.file_exists lock_path then Sys.remove lock_path;
  Unix.mkdir lock_path 0o700
;;

let error_code (result : Masc.Keeper_tool_execution.t) =
  match result.data with
  | Some (`Assoc fields) ->
    (match List.assoc_opt "error" fields with
     | Some (`String code) -> code
     | Some (_ : Yojson.Safe.t) | None -> fail "the refusal names no error")
  | Some (_ : Yojson.Safe.t) | None -> fail "the refusal has no data"
;;

let test_unrecordable_call_does_not_run () =
  with_runtime
  @@ fun ctx session_dir ->
  start session_dir;
  block_session_lock session_dir;
  match constitution_read ctx with
  | None -> fail "the call reached no handler"
  | Some result ->
    check string "refused for the record" "session_record_unwritten" (error_code result);
    check
      bool
      "refused before any effect"
      true
      (result.failure_effect_disposition = Tool_result.Proven_pre_effect);
    check
      bool
      "a runtime failure"
      true
      (result.disposition = Tool_result.Failed Tool_result.Runtime_failure)
;;

let same_writers expected actual =
  List.length expected = List.length actual
  && List.for_all (fun writer -> List.mem writer actual) expected
;;

let recorded_writers session_dir =
  match Record.record ~session_dir with
  | L.Recorded writers -> writers
  | L.Unrecorded -> fail "the record did not read"
;;

(* Without a sandbox factory the command stops before it runs, after its
   writers are recorded. *)
let execute ctx =
  let descriptor =
    match Runtime.descriptor_for_internal "tool_execute" with
    | Some descriptor -> descriptor
    | None -> fail "execute descriptor missing"
  in
  ignore
    (Runtime.handle ctx ~descriptor ~args:(`Assoc [ "command", `String "true" ])
     : Masc.Keeper_tool_execution.t option)
;;

let test_command_writers_follow_where_it_runs () =
  with_runtime
  @@ fun ctx session_dir ->
  start session_dir;
  execute
    { ctx with
      meta =
        { ctx.meta with
          sandbox_profile = Keeper_types_profile_sandbox.Docker
        ; network_mode = Keeper_types_profile_sandbox.Network_none
        }
    };
  check
    bool
    "a closed sandbox's output is the workspace's"
    true
    (same_writers [ L.Workspace ] (recorded_writers session_dir));
  execute
    { ctx with
      meta = { ctx.meta with sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh }
    };
  check
    bool
    "an SSH host's output is anyone's"
    true
    (same_writers [ L.Workspace; L.Unknown_writer ] (recorded_writers session_dir))
;;

let test_writers_a_handler_names_are_unknown_before_the_call () =
  let module E = Masc.Keeper_tool_effect in
  check
    bool
    "a handler that names the writers"
    true
    (E.writers_before_call
       (E.Known { effect_kind = E.Before_call L.Within; writers = E.At_handler })
     = [ L.Unknown_writer ]);
  check bool "an unresolved call" true (E.writers_before_call E.Unresolved = [ L.Unknown_writer ]);
  check
    bool
    "writers known before the call"
    true
    (E.writers_before_call
       (E.Known { effect_kind = E.At_handler; writers = E.Before_call [ L.Workspace ] })
     = [ L.Workspace ])
;;

let () =
  run
    "keeper_tool_entry"
    [ ( "entry"
      , [ test_case "a call's writers go on the record before it runs" `Quick
            test_writers_recorded_before_the_call
        ; test_case "an unrecorded session gets no line" `Quick
            test_unrecorded_session_gets_no_line
        ; test_case "a call whose writers cannot be recorded does not run" `Quick
            test_unrecordable_call_does_not_run
        ; test_case "a command's writers follow where it runs" `Quick
            test_command_writers_follow_where_it_runs
        ; test_case "writers a handler names are unknown before the call" `Quick
            test_writers_a_handler_names_are_unknown_before_the_call
        ] )
    ]
;;
