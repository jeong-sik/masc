(** A Keeper tool call puts the writers its result may bring in on the
    session record before it runs, and does not run when they cannot be
    recorded. Writers only its handler knows go on after it ran, before its
    result goes back (RFC a-turn-that-read-others-text-asks-before-acting-outward
    §3.3). *)

open Alcotest
module Runtime = Masc.Keeper_tool_runtime
module Record = Masc.Keeper_session_record
module Entry = Masc.Keeper_tool_entry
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
         ; release_post = (fun _ ~draft:_ -> Ok ())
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
       f ctx (Entry.place ~config ~meta:ctx.meta))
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

let start = Masc_test_deps.start_session_record

let lines place =
  match Record.read_lines place with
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
  @@ fun ctx place ->
  start place;
  ran_past_the_record "a recorded call was refused" (constitution_read ctx);
  match Record.record place with
  | L.Recorded [ L.Unknown_writer ] -> ()
  | L.Recorded (_ : Masc.Outside_text_writer.identity list) ->
    fail "the record holds other writers than the call's"
  | L.Unrecorded -> fail "the record did not read"
;;

let test_unrecorded_session_gets_no_line () =
  with_runtime
  @@ fun ctx place ->
  ran_past_the_record "an unrecorded session refused the call" (constitution_read ctx);
  check int "no line before a start" 0 (lines place)
;;

(* A directory where the record's lock file goes: the lock cannot be taken on
   any platform, the root user included. *)
let record_lock_path place =
  Filename.concat (Filename.dirname (Record.path place)) "session-record.lock"
;;

let block_record_lock place =
  let lock_path = record_lock_path place in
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
  @@ fun ctx place ->
  start place;
  block_record_lock place;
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

let recorded_writers place =
  match Record.record place with
  | L.Recorded writers -> writers
  | L.Unrecorded -> fail "the record did not read"
;;

(* Without a sandbox factory the command stops before it runs, after its
   writers are recorded. *)
let execute ?(args = `Assoc [ "command", `String "true" ]) ctx =
  let descriptor =
    match Runtime.descriptor_for_internal "tool_execute" with
    | Some descriptor -> descriptor
    | None -> fail "execute descriptor missing"
  in
  ignore
    (Runtime.handle ctx ~descriptor ~args
     : Masc.Keeper_tool_execution.t option)
;;

let test_command_writers_follow_where_it_runs () =
  with_runtime
  @@ fun ctx place ->
  start place;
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
    (same_writers [ L.Workspace ] (recorded_writers place));
  execute
    { ctx with
      meta = { ctx.meta with sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh }
    };
  check
    bool
    "an SSH host's output is anyone's"
    true
    (same_writers [ L.Workspace; L.Unknown_writer ] (recorded_writers place))
;;

let check_command_source ~admitted ~current ?override ~background expected () =
  with_runtime @@ fun ctx place ->
  let module Factory = Masc.Keeper_sandbox_factory in
  let meta =
    { ctx.meta with
      sandbox_profile = Keeper_types_profile_sandbox.Docker
    ; network_mode = current
    ; sandbox_image = Some "fixture-not-registered"
    }
  in
  let factory =
    Factory.create ~config:ctx.config ~meta:{ meta with network_mode = admitted }
      ?default_network_override:override ()
  in
  Fun.protect ~finally:(fun () -> Factory.cleanup factory) @@ fun () ->
  let cwd = Masc.Keeper_sandbox.host_root_abs_of_meta ~config:ctx.config meta in
  (match Factory.resolve factory ~cwd with
   | Runtime binding ->
     check bool "the turn retains its own network selection" true
       (binding.network_mode = Option.value override ~default:admitted)
   | Remote_ssh_profile | No_factory -> fail "expected a guest binding");
  start place;
  let args = `Assoc [ "argv", `List [ `String "true" ]; "run_in_background", `Bool background ] in
  execute ~args { ctx with meta; turn_sandbox_factory = Some factory };
  check bool "the command owner's network determines the recorded writer" true
    (same_writers [expected] (recorded_writers place))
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

module E = Masc.Keeper_tool_effect

(* A thread read's kind: its rows name their writers. *)
let at_handler = E.Known { effect_kind = E.Before_call L.Within; writers = E.At_handler }
let slack_writer = L.Slack_account (Some "T1", "U1")

let entered = function
  | Ok () -> ()
  | Error detail -> fail detail
;;

(* The record file becomes a directory: it no longer reads. *)
let break_record place =
  let path = Record.path place in
  Sys.remove path;
  Unix.mkdir path 0o700
;;

let test_the_writers_a_handler_names_go_on_the_record () =
  with_runtime
  @@ fun ctx place ->
  start place;
  let after ?(call_effect = at_handler) read_writers =
    entered (Entry.after_call ~config:ctx.config ~meta:ctx.meta call_effect ~read_writers)
  in
  entered (Entry.before_call ~config:ctx.config ~meta:ctx.meta at_handler);
  check bool "nothing before the rows are read" true (same_writers [] (recorded_writers place));
  after (Some [ slack_writer; L.Workspace ]);
  check
    bool
    "the writers the handler named"
    true
    (same_writers [ slack_writer; L.Workspace ] (recorded_writers place));
  after (Some []);
  check
    bool
    "rows with no writer add none"
    true
    (same_writers [ slack_writer; L.Workspace ] (recorded_writers place));
  after None;
  check
    bool
    "a handler that named none brought in anyone's"
    true
    (same_writers [ slack_writer; L.Workspace; L.Unknown_writer ] (recorded_writers place));
  after
    ~call_effect:(E.Known { effect_kind = E.Before_call L.Within; writers = E.Before_call [ L.Workspace ] })
    (Some [ L.Bot_app "B1" ]);
  check
    bool
    "a call whose writers were known before adds nothing after"
    true
    (same_writers [ slack_writer; L.Workspace; L.Unknown_writer ] (recorded_writers place))
;;

(* A network request cannot wait for the response to name the writers.
   Only the web handler has the sources of the answer it actually gives. *)
let test_a_call_beyond_reading_records_anyone_before_it_runs () =
  with_runtime
  @@ fun ctx place ->
  start place;
  let fetch = E.Known { effect_kind = E.Before_call L.Sends_to_network; writers = E.At_handler } in
  entered (Entry.before_call ~config:ctx.config ~meta:ctx.meta fetch);
  check
    bool
    "anyone's, before it runs"
    true
    (same_writers [ L.Unknown_writer ] (recorded_writers place));
  entered
    (Entry.after_call ~config:ctx.config ~meta:ctx.meta fetch ~read_writers:(Some [ slack_writer ]));
  check
    bool
    "the generic hook does not take an unrelated name"
    true
    (same_writers [ L.Unknown_writer ] (recorded_writers place))
;;

let with_web f =
  with_runtime @@ fun ctx place ->
  start place;
  (match Masc.Keeper_gate_mode.set ctx.config ~actor:"test" Auto_judge with
   | Error detail -> fail detail
   | Ok _ -> ());
  f ctx place
;;

let web_call ctx name args =
  match Runtime.descriptor_for_internal name with
  | None -> failf "missing descriptor %s" name
  | Some descriptor ->
    (match Runtime.handle ctx ~descriptor ~args with
     | None -> failf "no handler for %s" name
     | Some result -> result)
;;

let completed (result : Masc.Keeper_tool_execution.t) =
  match result.disposition with
  | Tool_result.Completed () -> ()
  | Tool_result.Failed _ | Tool_result.Deferred () -> fail result.raw_output
;;

let with_page ~before_return ~final_url =
  Masc.Tool_misc_web_fetch.with_http_fetch_for_test
    (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _ ->
       before_return ();
       Ok
         { Masc.Tool_misc_web_fetch.http_status = Some 200
         ; final_url
         ; redirect_count = 1
         ; content_type = Some "text/plain"
         ; downloaded_bytes = None
         ; body = "An unrelated link https://body.example.org/article"
         })
;;

let test_web_fetch_sources () =
  Masc_test_deps.with_process_env "MASC_WEB_SEARCH_CACHE_TTL_SEC" (Some "600")
  @@ fun () ->
  with_web @@ fun ctx place ->
  let received_answer = ref false in
  let before_return () =
    check bool "one network request" false !received_answer;
    received_answer := true;
    check bool "unknown before the response" true
      (same_writers [ L.Unknown_writer ] (recorded_writers place))
  in
  with_page ~before_return ~final_url:"https://News.Example.org.:8443/article?key=123"
  @@ fun () ->
  let fetch ctx place =
    completed (web_call ctx "masc_web_fetch"
      (`Assoc [ "url", `String "https://start.example.org/go" ]));
    check bool "only the final host, and unknown" true
      (same_writers [ L.Unknown_writer; L.Web_domain "news.example.org" ] (recorded_writers place))
  in
  fetch ctx place;
  check bool "the network answered" true !received_answer;
  let meta = { ctx.meta with name = "second-reader" } in
  let other = Entry.place ~config:ctx.config ~meta in
  start other;
  fetch { ctx with meta } other
;;

let test_web_search_sources () =
  with_web @@ fun ctx place ->
  let search ~query ~include_content outcome =
    Masc.Tool_misc_web_search.with_simulated_search_for_test ~outcomes:[ "brave", outcome ]
    @@ fun () ->
    web_call ctx "masc_web_search"
      (`Assoc [ "query", `String query; "includeContent", `Bool include_content ])
  in
  completed (search ~query:"empty" ~include_content:false `Empty);
  check bool "empty answer names no website" true
    (same_writers [ L.Unknown_writer ] (recorded_writers place));
  let cited = "https://hit.example.org/from-search" in
  let hits = `Hits [ "First", cited, "https://snippet.example.org" ] in
  completed (search ~query:"plain" ~include_content:false hits);
  check bool "result row, no link inside the snippet" true
    (same_writers [ L.Unknown_writer; L.Web_domain "hit.example.org" ] (recorded_writers place));
  with_page ~before_return:(fun () -> ()) ~final_url:"https://page.example.org/path"
  @@ fun () ->
  completed (search ~query:"plain" ~include_content:true hits);
  completed (search ~query:"grounded" ~include_content:false
    (`Grounded [ "https://excerpt.example.org/from-engine", "Title", [ "Text" ] ]));
  check bool "the row, the page behind it and the cited excerpt" true
    (same_writers
       [ L.Unknown_writer; L.Web_domain "hit.example.org"; L.Web_domain "page.example.org"
       ; L.Web_domain "excerpt.example.org" ]
       (recorded_writers place))
;;

let test_web_page_withheld ~search () =
  Masc_test_deps.with_process_env "MASC_WEB_SEARCH_CACHE_TTL_SEC" (Some "600")
  @@ fun () ->
  with_web @@ fun ctx place ->
  let first = "https://first.example.org/article" in
  let last = "https://last.example.org/article" in
  let urls = if search then [first; last] else [last] in
  let body url = "private article " ^ url ^ " " ^ String.make 500 'x' in
  let store = Tool_blob_store.create ~base_path:ctx.config.base_path in
  let index =
    List.fold_left Filename.concat (Masc.Workspace.masc_dir ctx.config)
      [ Masc.Tool_misc_web_fetch.artifacts_dirname; "web-fetch"; "index.jsonl" ]
  in
  let blob url =
    let sha256 = Tool_blob_store.prepare_payload ~bytes:(body url) |> Tool_blob_store.prepared_sha256 in
    match Tool_blob_store.fetch store ~sha256 with
    | Ok found -> found
    | Error error -> fail (Tool_blob_store.fetch_error_to_string error)
  in
  let calls = ref [] in
  let run ~block =
    Masc.Tool_misc_web_fetch.with_http_fetch_for_test
      (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ url ->
         calls := url :: !calls;
         if block && String.equal url last then block_record_lock place;
         Ok
           { Masc.Tool_misc_web_fetch.http_status = Some 200
           ; final_url = url
           ; redirect_count = 0
           ; content_type = Some "text/plain"
           ; downloaded_bytes = None
           ; body = body url
           })
    @@ fun () ->
    if search then
      web_call ctx "masc_web_search"
        (`Assoc [ "query", `String "long pages"; "includeContent", `Bool true; "contentMaxChars", `Int 100 ])
    else
      web_call ctx "masc_web_fetch" (`Assoc [ "url", `String last; "maxChars", `Int 100 ])
  in
  let hits = List.map (fun url -> url, url, "excerpt") urls in
  Masc.Tool_misc_web_search.with_simulated_search_for_test ~outcomes:[ "brave", `Hits hits ]
  @@ fun () ->
  let result = run ~block:true in
  check (list string) "all requests ran" urls (List.rev !calls);
  check string "the record failed" "session_record_unwritten" (error_code result);
  check bool "the request already ran" true
    (result.disposition = Tool_result.Failed Tool_result.Runtime_failure
     && result.failure_effect_disposition = Tool_result.Proven_post_effect);
  check bool "the page is withheld" false
    (String_util.contains_substring result.raw_output "private article");
  check bool "no alternate payload" true
    (result.content_blocks = None && result.retained_artifacts = [] && result.metadata = None);
  check bool "no source index" false (Sys.file_exists index);
  List.iter (fun url -> check (option string) "not stored" None (blob url)) urls;
  Unix.rmdir (record_lock_path place);
  calls := [];
  completed (run ~block:false);
  check (list string) "a new request cannot reuse the withheld pages" urls (List.rev !calls);
  check bool "indexed after recording" true (Sys.file_exists index);
  List.iter (fun url -> check (option string) "full text available" (Some (body url)) (blob url)) urls
;;

let test_a_read_needs_a_record_that_reads () =
  with_runtime
  @@ fun ctx place ->
  start place;
  break_record place;
  check
    bool
    "refused before it runs"
    true
    (Result.is_error (Entry.before_call ~config:ctx.config ~meta:ctx.meta at_handler));
  check
    bool
    "its result is held back"
    true
    (Result.is_error
       (Entry.after_call
          ~config:ctx.config
          ~meta:ctx.meta
          at_handler
          ~read_writers:(Some [ slack_writer ])))
;;

let surface_read ctx =
  let descriptor =
    match Runtime.descriptor_for_internal "keeper_surface_read" with
    | Some descriptor -> descriptor
    | None -> fail "surface read descriptor missing"
  in
  match Runtime.handle ctx ~descriptor ~args:(`Assoc [ "surface", `String "dashboard" ]) with
  | Some result -> result
  | None -> fail "the read reached no handler"
;;

(* An empty page of the Keeper's own chat history shows no row. *)
let test_a_read_through_handle_adds_the_rows_it_shows () =
  with_runtime
  @@ fun ctx place ->
  start place;
  let result = surface_read ctx in
  check
    bool
    "the page was read"
    true
    (match result.disposition with
     | Tool_result.Completed () -> true
     | Tool_result.Deferred () | Tool_result.Failed (_ : Tool_result.tool_failure_class) -> false);
  check bool "an empty page adds no writer" true (same_writers [] (recorded_writers place))
;;

(* A history line the dashboard gate verified names its writer, and the read
   adds that writer, not anyone's. *)
let test_a_history_read_adds_the_writers_of_its_lines () =
  with_runtime
  @@ fun ctx place ->
  start place;
  let person =
    match Authz_types.User_id.of_string "alice" with
    | Ok person -> person
    | Error error -> fail (Authz_id.error_to_string error)
  in
  let delivery_key =
    match Keeper_chat_delivery_identity.Request_id.of_string "history-line" with
    | Ok id -> Keeper_chat_delivery_identity.Operation id
    | Error detail -> fail detail
  in
  (match
     Masc.Keeper_chat_store.append_user_message_once
       ~base_dir:ctx.config.Masc.Workspace.base_path
       ~keeper_name:ctx.meta.name
       ~delivery_key
       ~content:"hello"
       ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
       ~dashboard_sender:person
       ~speaker:
         { Masc.Keeper_chat_store.speaker_id = None
         ; speaker_name = None
         ; speaker_authority = Masc.Keeper_chat_store.Owner
         }
       ()
   with
   | Ok (Masc.Keeper_chat_store.Appended _ | Masc.Keeper_chat_store.Already_present _) -> ()
   | Error detail -> fail detail);
  let result = surface_read ctx in
  check bool "the page was read" true (result.disposition = Tool_result.Completed ());
  check
    bool
    "its line's writer"
    true
    (same_writers [ L.Masc_person person ] (recorded_writers place))
;;

(* The Keeper read a guest and wrote a row, and its history was cleared before
   or after that. The row does not say whose text it was made from. A read that
   gives back a row of the ended conversation names the guest again, and a row
   of the running one names nobody more. The row may note no turn: then its
   place in the chat file tells which conversation it is of. *)
let test_a_read_of_the_keepers_own_row ~turn ~before_the_clear () =
  with_runtime
  @@ fun ctx place ->
  let base_dir = ctx.config.Masc.Workspace.base_path in
  let keeper_name = ctx.meta.name in
  let guest = L.Discord_account "300000000000000003" in
  let turn_ref number = Ids.Turn_ref.make ~trace_id:trace ~absolute_turn:number in
  let ok = function
    | Ok value -> value
    | Error detail -> fail detail
  in
  let says () =
    let (_ : string) =
      ok
        (Masc.Keeper_chat_store.append_assistant_message_result ~base_dir ~keeper_name
           ~content:"the guest asked for a build"
           ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
           ?turn_ref:(Option.map turn_ref turn)
           ())
    in
    ()
  in
  let clear () =
    let chat_end =
      ok (Masc.Keeper_chat_store.open_transcript ~base_dir ~keeper_name)
      |> Option.fold ~none:0 ~some:(fun (transcript : Masc.Keeper_chat_store.transcript) ->
        transcript.rows_end)
    in
    Masc_test_deps.clear_session_record place ~next_turn:(turn_ref 4) ~chat_end
  in
  start place;
  entered (Record.enter place [ guest ]);
  if before_the_clear
  then (
    says ();
    clear ())
  else (
    clear ();
    says ());
  check bool "the clear left nobody" true (same_writers [] (recorded_writers place));
  let result = surface_read ctx in
  check bool "the page was read" true (result.disposition = Tool_result.Completed ());
  check
    bool
    "the writers the row brings"
    true
    (same_writers
       (if before_the_clear then [ guest; L.Unknown_writer ] else [ L.Unknown_writer ])
       (recorded_writers place))
;;

let test_a_read_through_handle_does_not_run_on_an_unreadable_record () =
  with_runtime
  @@ fun ctx place ->
  start place;
  break_record place;
  let result = surface_read ctx in
  check string "refused for the record" "session_record_unwritten" (error_code result);
  check
    bool
    "refused before any effect"
    true
    (result.failure_effect_disposition = Tool_result.Proven_pre_effect)
;;

let analyze ctx fields =
  let descriptor =
    match Runtime.descriptor_for_internal "keeper_analyze_image" with
    | Some descriptor -> descriptor
    | None -> fail "image analysis descriptor missing"
  in
  match Runtime.handle ctx ~descriptor ~args:(`Assoc fields) with
  | Some result -> result
  | None -> fail "the analysis reached no handler"
;;

(* An official client's built-in tools, and the MCP servers Claude Code
   launches for a Keeper, read without passing masc. A turn that has either
   records anyone before it runs, in the record its tool calls use (§3.5). *)
let test_built_in_reads_record_anyone_before_the_turn () =
  with_runtime
  @@ fun ctx place ->
  start place;
  let record ~declared_servers posture =
    Entry.record_native_reads
      ~base_path:ctx.config.Masc.Workspace.base_path
      ~keeper_name:ctx.meta.name
      ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = trace })
      ~declared_servers
      posture
  in
  check
    bool
    "no built-in reads and no declared server"
    true
    (Result.is_ok (record ~declared_servers:false Runtime_native_tools.Native_none));
  check int "add no line" 1 (lines place);
  check
    bool
    "declared servers"
    true
    (Result.is_ok (record ~declared_servers:true Runtime_native_tools.Native_none));
  check int "add anyone" 2 (lines place);
  check
    bool
    "built-in reads"
    true
    (Result.is_ok (record ~declared_servers:false Runtime_native_tools.Native_read));
  check
    bool
    "anyone is on the record"
    true
    (same_writers [ L.Unknown_writer ] (recorded_writers place));
  break_record place;
  check
    bool
    "a record that cannot be written stops the turn"
    true
    (Result.is_error (record ~declared_servers:false Runtime_native_tools.Native_full))
;;

(* The record and the handler read one source: a path alone is a sandbox
   image, and a path beside a stored image is refused, recorded as anyone's. *)
let test_an_image_call_records_the_image_it_reads () =
  with_runtime
  @@ fun ctx place ->
  start place;
  let query = "query", `String "what is shown?" in
  ignore (analyze ctx [ "path", `String "shots/a.png"; query ] : Masc.Keeper_tool_execution.t);
  check
    bool
    "a sandbox image is the workspace's"
    true
    (same_writers [ L.Workspace ] (recorded_writers place));
  let mixed =
    analyze ctx [ "path", `String "shots/a.png"; "attachment_id", `String "att_00"; query ]
  in
  check
    bool
    "a path beside a stored image is refused"
    true
    (mixed.disposition = Tool_result.Failed Tool_result.Policy_rejection);
  check
    bool
    "and recorded as anyone's"
    true
    (same_writers [ L.Workspace; L.Unknown_writer ] (recorded_writers place))
;;

(* Who wrote a message, from who spoke and where it came in (RFC
   a-turn-that-read-others-text-asks-before-acting-outward §3.1). *)
let test_a_message_is_written_by_its_speaker () =
  let module Input = Masc.Keeper_input_entry in
  let module Speaker = Masc.Keeper_input_speaker in
  let ok = function
    | Ok value -> value
    | Error detail -> fail detail
  in
  let dashboard = ok (Keeper_continuation_channel.dashboard ~thread_id:"t1") in
  let shown = function
    | Input.Spoken identity ->
      Yojson.Safe.to_string (Masc.Outside_text_writer.identity_to_json identity)
    | Input.Keeper_row -> "keeper_row"
  in
  let identity identity = shown (Input.Spoken identity) in
  let writer
        ?(accounts_off = fun () -> fail "asked whether accounts are off")
        ?dashboard_sender
        ?(surface = Masc.Surface_ref.Dashboard { session_id = None })
        ?(reply_to = dashboard)
        speaker
    =
    shown (Input.speaker_writer ~accounts_off ~dashboard_sender ~surface ~reply_to speaker)
  in
  let person =
    match Authz_types.User_id.of_string "alice" with
    | Ok person -> person
    | Error error -> fail (Authz_id.error_to_string error)
  in
  check string "the person the route verified" (identity (L.Masc_person person))
    (writer ~dashboard_sender:person Speaker.Owner);
  check string "the console of an installation without accounts"
    (identity L.Operator_console)
    (writer ~accounts_off:(fun () -> true) Speaker.Owner);
  check string "nobody verified on an installation with accounts"
    (identity L.Unknown_writer)
    (writer ~accounts_off:(fun () -> false) Speaker.Owner);
  let external_ user_id =
    Speaker.External { Speaker.channel = "gate"; user_id; user_name = Some "민수" }
  in
  List.iter
    (fun (label, speaker) ->
      check string (label ^ " in the workspace the sender was judged in")
        (identity (L.Slack_account (Some "TW", "U1")))
        (writer
           ~surface:
             (Masc.Surface_ref.Slack
                { team_id = Some "TA"; channel_id = "C1"; channel_name = None; thread_ts = None })
           ~reply_to:
             (ok
                (Keeper_continuation_channel.slack ~sender_team_id:(Some "TW")
                   ~team_id:(Some "TA") ~channel_id:"C1" ~thread_ts:None ~user_id:"U1"))
           speaker))
    [ "a Slack account", external_ (Some "U1")
    ; ( "the owner's Slack account"
      , Speaker.Owner_account
          { Speaker.channel = "slack"; user_id = Some "U1"; user_name = None } )
    ];
  let discord =
    Masc.Surface_ref.Discord
      { guild_id = Some "G1"
      ; channel_id = "C1"
      ; channel_name = None
      ; parent_channel_id = None
      ; thread_id = None
      }
  in
  check string "a Discord account" (identity (L.Discord_account "D1"))
    (writer ~surface:discord (external_ (Some "D1")));
  check string "a Discord speaker without a user id" (identity L.Unknown_writer)
    (writer ~surface:discord (external_ None));
  check string "an agent session's name is not verified" (identity L.Unknown_writer)
    (writer (Speaker.Agent_session "codex"));
  match Masc.Keeper_identity.Keeper_id.of_string "keeper-1" with
  | None -> fail "keeper id"
  | Some keeper ->
    check string "a Keeper's message is its row" "keeper_row" (writer (Speaker.Keeper keeper))
;;

(* A chat turn's rendered input goes on the record before the turn runs: each
   input's writer, a Keeper's row as anyone, quoted lines by who wrote them.
   A host note and a line that restates the input add no one. *)
let test_a_turns_input_writers_go_on_the_record_before_it_runs () =
  with_runtime
  @@ fun ctx place ->
  start place;
  let module Input = Masc.Keeper_input_entry in
  let reply_to =
    match Keeper_continuation_channel.dashboard ~thread_id:"t1" with
    | Ok channel -> channel
    | Error detail -> fail detail
  in
  let input writer quoted =
    { Input.speaker = Masc.Keeper_input_speaker.Person Masc.Keeper_input_speaker.Owner
    ; writer
    ; surface = Masc.Surface_ref.Dashboard { session_id = None }
    ; received_at = 0.
    ; reply_to
    ; quoted
    ; blocks = []
    }
  in
  let writers =
    Input.writers
      [ input
          (Input.Spoken (L.Discord_account "D1"))
          [ Input.Host_note "[messages that did not ask you to answer]"
          ; Input.Speaker_line "[message_id 1 mentions: 민수 (user_id D3)]"
          ; Input.Written_by (L.Discord_account "D2", "> [user_id D2] 지나: 이거 봐")
          ; Input.Written_by (L.Discord_account "D1", "> [user_id D1] 나: 아까 말")
          ]
      ; input Input.Keeper_row []
      ]
  in
  check
    (list string)
    "each writer once, in order"
    [ "D1"; "D2"; "unknown" ]
    (List.map
       (function
         | L.Discord_account id -> id
         | L.Unknown_writer -> "unknown"
         | L.Slack_account _ | L.Masc_person _ | L.Operator_console | L.Bot_app _
         | L.Web_domain _ | L.Addon_output _ | L.Workspace -> "other")
       writers);
  let record = Entry.record_input_writers ~config:ctx.config ~meta:ctx.meta in
  check bool "no writers" true (Result.is_ok (record []));
  check int "add no line" 1 (lines place);
  check bool "recorded" true (Result.is_ok (record writers));
  check
    bool
    "they are on the session's record"
    true
    (same_writers writers (recorded_writers place));
  break_record place;
  check
    bool
    "a record that cannot be written stops the turn"
    true
    (Result.is_error (record [ L.Operator_console ]))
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
        ; test_case "foreground keeps the online turn binding" `Quick
            (check_command_source ~admitted:Network_inherit ~current:Network_none
               ~background:false L.Unknown_writer)
        ; test_case "foreground keeps the offline turn binding" `Quick
            (check_command_source ~admitted:Network_none ~current:Network_inherit
               ~background:false L.Workspace)
        ; test_case "foreground uses the factory's network override" `Quick
            (check_command_source ~admitted:Network_none ~current:Network_none
               ~override:Network_inherit ~background:false L.Unknown_writer)
        ; test_case "background uses its own fresh factory" `Quick
            (check_command_source ~admitted:Network_inherit ~current:Network_none
               ~background:true L.Workspace)
        ; test_case "writers a handler names are unknown before the call" `Quick
            test_writers_a_handler_names_are_unknown_before_the_call
        ] )
    ; ( "handler writers"
      , [ test_case "the writers a handler names go on the record" `Quick
            test_the_writers_a_handler_names_go_on_the_record
        ; test_case "a call beyond reading records anyone before it runs" `Quick
            test_a_call_beyond_reading_records_anyone_before_it_runs
        ; test_case "a redirect and its cached answer name the final host" `Quick
            test_web_fetch_sources
        ; test_case "search results, pages and excerpts keep their sources" `Quick
            test_web_search_sources
        ; test_case "a withheld fetch publishes no artifact" `Quick
            (test_web_page_withheld ~search:false)
        ; test_case "a withheld search publishes none of its pages" `Quick
            (test_web_page_withheld ~search:true)
        ; test_case "a read needs a record that reads" `Quick
            test_a_read_needs_a_record_that_reads
        ; test_case "a read through handle adds the rows it shows" `Quick
            test_a_read_through_handle_adds_the_rows_it_shows
        ; test_case "a history read adds the writers of its lines" `Quick
            test_a_history_read_adds_the_writers_of_its_lines
        ; test_case "a read of an ended conversation's row names its writers" `Quick
            (test_a_read_of_the_keepers_own_row ~turn:(Some 3) ~before_the_clear:true)
        ; test_case "and one that notes no turn" `Quick
            (test_a_read_of_the_keepers_own_row ~turn:None ~before_the_clear:true)
        ; test_case "a read of the running conversation's row names nobody more" `Quick
            (test_a_read_of_the_keepers_own_row ~turn:(Some 4) ~before_the_clear:false)
        ; test_case "nor does one that notes no turn" `Quick
            (test_a_read_of_the_keepers_own_row ~turn:None ~before_the_clear:false)
        ; test_case "a read through handle does not run on an unreadable record" `Quick
            test_a_read_through_handle_does_not_run_on_an_unreadable_record
        ; test_case "an image call records the image it reads" `Quick
            test_an_image_call_records_the_image_it_reads
        ; test_case "built-in reads record anyone before the turn" `Quick
            test_built_in_reads_record_anyone_before_the_turn
        ; test_case "a message is written by its speaker" `Quick
            test_a_message_is_written_by_its_speaker
        ; test_case "a turn's input writers go on the record before it runs" `Quick
            test_a_turns_input_writers_go_on_the_record_before_it_runs
        ] )
    ]
;;
