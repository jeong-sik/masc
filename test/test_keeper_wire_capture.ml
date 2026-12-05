(** Tests for [Keeper_wire_capture] (Phase O observability).

    Covers: env-flag parsing, disabled = no filesystem writes, and enabled =
    one redacted dated jsonl with the expected fields. *)

module Wire = Masc.Keeper_wire_capture
module Context_digest = Masc.Keeper_context_digest
module Keeper_metrics = Keeper_metrics
module Metrics = Masc.Otel_metric_store
module Secret_projection = Masc.Keeper_secret_projection

let flag = "MASC_KEEPER_WIRE_CAPTURE"

external unsetenv : string -> unit = "masc_test_unsetenv"

let with_env key value f =
  let prev = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () ->
      match prev with
      | Some v -> Unix.putenv key v
      | None -> unsetenv key)
    f

let with_flag value f = with_env flag value f

let contains ~needle haystack =
  let nl = String.length needle and hl = String.length haystack in
  if nl = 0 then true
  else
    let rec loop i =
      i + nl <= hl && (String.equal (String.sub haystack i nl) needle || loop (i + 1))
    in
    loop 0

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in ic)
    (fun () -> really_input_string ic (in_channel_length ic))

(* Recursively collect every *.jsonl under [dir]. *)
let rec find_jsonl dir =
  if not (Sys.file_exists dir) then []
  else if Sys.is_directory dir then
    Sys.readdir dir |> Array.to_list
    |> List.concat_map (fun e -> find_jsonl (Filename.concat dir e))
  else if Filename.check_suffix dir ".jsonl" then [ dir ]
  else []

let parse_single_jsonl content =
  let lines =
    String.split_on_char '\n' content
    |> List.filter (fun line -> not (String.equal "" (String.trim line)))
  in
  match lines with
  | [ line ] -> Yojson.Safe.from_string line
  | _ -> Alcotest.failf "expected exactly one JSONL record, got %d" (List.length lines)
;;

(* Where a capture under [base] must land. Spelled out here rather than
   taken from the code under test, so a record written anywhere else under
   [base] is not found. *)
let wire_capture_dir base =
  Filename.concat (Filename.concat base ".masc") "wire-capture"
;;

let read_single_json_record base =
  let files = find_jsonl (wire_capture_dir base) in
  Alcotest.(check int) "exactly one jsonl written" 1 (List.length files);
  read_file (List.hd files) |> parse_single_jsonl
;;

let json_member key json = Yojson.Safe.Util.member key json

let json_string key json =
  match json_member key json with
  | `String value -> value
  | other ->
    Alcotest.failf "field %s must be string, got %s" key (Yojson.Safe.to_string other)
;;

let check_json_string label key expected json =
  Alcotest.(check string) label expected (json_string key json)
;;

let check_json_int label key expected json =
  match json_member key json with
  | `Int actual -> Alcotest.(check int) label expected actual
  | other ->
    Alcotest.failf "field %s must be int, got %s" key (Yojson.Safe.to_string other)
;;

let check_json_bool label key expected json =
  match json_member key json with
  | `Bool actual -> Alcotest.(check bool) label expected actual
  | other ->
    Alcotest.failf "field %s must be bool, got %s" key (Yojson.Safe.to_string other)
;;

let check_json_null label key json =
  match json_member key json with
  | `Null -> ()
  | other ->
    Alcotest.failf "%s: field %s must be null, got %s" label key
      (Yojson.Safe.to_string other)
;;

(* Decode the row's [tools_ref] and fetch the redacted schema array it points
   at from the shared blob store, failing loudly on any malformed or missing
   link so a broken reference chain cannot pass as an empty surface. *)
let fetch_tools_blob ~base json =
  match
    Tool_output.normalized_artifact_ref_of_json (json_member "tools_ref" json)
  with
  | Tool_output.Not_normalized_artifact_ref ->
    Alcotest.failf "tools_ref is not a normalized artifact reference: %s"
      (Yojson.Safe.to_string (json_member "tools_ref" json))
  | Tool_output.Invalid_normalized_artifact_ref { detail } ->
    Alcotest.failf "tools_ref is malformed: %s" detail
  | Tool_output.Decoded_normalized_artifact_ref reference ->
    let store = Tool_blob_store.create ~base_path:base in
    (match
       Tool_blob_store.fetch store ~sha256:reference.Tool_output.sha256
     with
     | Ok (Some bytes) -> reference, bytes
     | Ok None -> Alcotest.fail "tools blob missing from the store"
     | Error error ->
       Alcotest.failf "tools blob fetch failed: %s"
         (Tool_blob_store.fetch_error_to_string error))
;;

let tools_blob_path ~base (reference : Tool_output.artifact_ref) =
  let store = Tool_blob_store.create ~base_path:base in
  Filename.concat (Tool_blob_store.root_dir store)
    (Filename.concat (String.sub reference.sha256 0 2) reference.sha256)
;;

let request_rows base =
  find_jsonl (wire_capture_dir base)
  |> List.concat_map (fun path ->
       read_file path |> String.split_on_char '\n'
       |> List.filter (fun line -> not (String.equal "" (String.trim line)))
       |> List.map Yojson.Safe.from_string)
;;

let with_open_blob path f =
  let descriptor = Unix.openfile path [Unix.O_RDONLY; Unix.O_CLOEXEC] 0 in
  Fun.protect ~finally:(fun () -> Unix.close descriptor)
    (fun () -> f (Unix.fstat descriptor))
;;

let metric_value name ~labels =
  Metrics.metric_value_or_zero name ~labels ()
;;

let check_metric_delta label name ~labels f =
  let before = metric_value name ~labels in
  f ();
  let after = metric_value name ~labels in
  Alcotest.(check (float 0.0001)) label (before +. 1.0) after
;;

let write_failures_metric = Keeper_metrics.(to_string WireCaptureWriteFailures)
let record_skipped_metric = Keeper_metrics.(to_string WireCaptureRecordSkipped)

let projected_secret = "wire-capture-projected-secret-value"

let install_projected_secret ~base_path ~keeper_name =
  match
    Secret_projection.set_env_entry
      ~base_path
      ~keeper_name
      ~scope:Secret_projection.Keeper_secret
      ~name:"WIRE_CAPTURE_TEST_SECRET"
      ~value:projected_secret
  with
  | Ok () -> ()
  | Error detail -> Alcotest.failf "failed to install projected secret: %s" detail

let check_enabled_value label value expected =
  with_flag value (fun () -> Alcotest.(check bool) label expected (Wire.enabled ()))

let enabled_parsing () =
  check_enabled_value "1 enables" "1" true;
  check_enabled_value "true enables" "true" true;
  check_enabled_value "YES (case-insensitive) enables" "YES" true;
  check_enabled_value "on enables" "on" true;
  check_enabled_value "empty disables" "" false;
  check_enabled_value "0 disables" "0" false;
  (* Env reads are strict: a value that is not a boolean is refused, not
     read as off. *)
  with_flag "nope" (fun () ->
    match Wire.enabled () with
    | (_ : bool) -> Alcotest.fail "an unknown value must be refused, not read as off"
    | exception Env_config_core.Config_error _ -> ())

let env_is_restored () =
  unsetenv flag;
  Alcotest.(check (option string)) "starts unset" None (Sys.getenv_opt flag);
  with_flag "1" (fun () ->
    Alcotest.(check bool) "enabled inside scope" true (Wire.enabled ()));
  Alcotest.(check (option string)) "restored unset" None (Sys.getenv_opt flag)

let disabled_is_noop () =
  with_flag "" (fun () ->
    let base = Filename.temp_dir "wirecap_off" "" in
    Wire.capture_request ~base_path:base ~keeper_name:"alpha"
      ~turn_id:1
      ~agent_core_turn:1 ~system_prompt:"sys" ~extra_system_context:None
      ~user_message:"u" ~history_messages:[] ~tools:[] ();
    Alcotest.(check (list string))
      "no jsonl written when disabled" [] (find_jsonl base))

let enabled_writes_redacted () =
  with_flag "1" (fun () ->
    let base = Filename.temp_dir "wirecap_on" "" in
    install_projected_secret ~base_path:base ~keeper_name:"alpha";
    let history =
      [
        Agent_core.Types.assistant_msg "좋아, 연구 시작한다";
        Agent_core.Types.user_msg "continue";
      ]
    in
    Wire.capture_request ~base_path:base ~keeper_name:"alpha"
      ~turn_id:7
      ~agent_core_turn:3
      ~system_prompt:("token " ^ projected_secret ^ " end")
      ~extra_system_context:(Some "dynamic context")
      ~user_message:"hello world" ~history_messages:history ~tools:[] ();
    let files = find_jsonl (wire_capture_dir base) in
    Alcotest.(check int) "exactly one jsonl written" 1 (List.length files);
    let content = read_file (List.hd files) in
    let json = parse_single_jsonl content in
    Alcotest.(check bool) "projected secret is redacted" false
      (contains ~needle:projected_secret content);
    Alcotest.(check bool) "redaction marker present" true
      (contains ~needle:"[REDACTED]" (json_string "system_prompt" json));
    check_json_string "request kind recorded" "kind" "request" json;
    check_json_string "keeper name recorded" "keeper" "alpha" json;
    check_json_int "turn_id recorded" "turn_id" 7 json;
    check_json_int "agent_core_turn recorded" "agent_core_turn" 3 json;
    check_json_null "missing trace_id is null" "trace_id" json;
    check_json_string "extra context recorded" "extra_system_context"
      "dynamic context" json;
    check_json_bool "extra context presence recorded"
      "extra_system_context_present" true json;
    check_json_int "extra context bytes recorded"
      "extra_system_context_bytes"
      (String.length "dynamic context")
      json;
    check_json_int "empty tool count recorded" "tool_count" 0 json;
    check_json_int "empty tool schema bytes recorded" "tool_schema_bytes"
      (String.length "[]") json;
    let _reference, tools_bytes = fetch_tools_blob ~base json in
    Alcotest.(check string) "empty tool schemas stored as [] blob" "[]"
      tools_bytes;
    check_json_string "user message recorded" "user_message" "hello world" json;
    check_json_int "history_message_count recorded" "history_message_count" 2
      json;
    check_json_string "history digest matches the manifest projection"
      "history_messages_digest"
      (Context_digest.message_texts_as_joined history)
      json;
    Alcotest.(check bool) "replayed message text is not written" false
      (contains ~needle:"좋아, 연구 시작한다" content))

(* The record must not scale with the replayed conversation: [capture_request]
   runs once per agent-core turn, so a per-message payload made a single record as
   large as the checkpoint and exhausted the day-file byte budget within a few
   turns. Growing the history by three orders of magnitude must leave the
   record the same size apart from the message count. *)
let record_size_is_independent_of_history_length () =
  with_flag "1" (fun () ->
    let capture ~history_messages =
      let base = Filename.temp_dir "wirecap_size" "" in
      Wire.capture_request ~base_path:base
        ~keeper_name:"alpha" ~turn_id:1 ~agent_core_turn:1 ~system_prompt:"sys"
        ~extra_system_context:None ~user_message:"u" ~history_messages
        ~tools:[] ();
      match find_jsonl (wire_capture_dir base) with
      | [ path ] -> String.length (read_file path)
      | files ->
        Alcotest.failf "expected one jsonl, got %d" (List.length files)
    in
    let long_history =
      List.init 2000 (fun i ->
        Agent_core.Types.assistant_msg
          (Printf.sprintf "replayed turn %d: %s" i (String.make 200 'x')))
    in
    let short = capture ~history_messages:[] in
    let long = capture ~history_messages:long_history in
    (* The only length difference is the decimal width of the message count. *)
    Alcotest.(check bool)
      (Printf.sprintf
         "2000-message history must not inflate the record (short=%d long=%d)"
         short long)
      true
      (abs (long - short) < 32))

let request_captures_exact_redacted_tool_schemas () =
  with_flag "1" (fun () ->
    let base = Filename.temp_dir "wirecap_tools" "" in
    install_projected_secret ~base_path:base ~keeper_name:"alpha";
    let tool =
      Agent_core.Tool.create
        ~name:"probe_tool"
        ~description:("search with " ^ projected_secret)
        ~parameters:
          [ { Agent_core.Types.name = "query"
            ; description = "query " ^ projected_secret
            ; param_type = Agent_core.Types.String
            ; required = true
            }
          ]
        (fun _input -> Ok { Agent_core.Types.content = "ok"; content_blocks = None; _meta = None })
    in
    let raw_tools = `List [ Agent_core.Tool.schema_to_json tool ] in
    Wire.capture_request ~base_path:base ~keeper_name:"alpha"
      ~turn_id:8
      ~agent_core_turn:2 ~system_prompt:"sys" ~extra_system_context:None
      ~user_message:"hello" ~history_messages:[] ~tools:[ tool ] ();
    let files = find_jsonl (wire_capture_dir base) in
    Alcotest.(check int) "exactly one jsonl written" 1 (List.length files);
    let content = read_file (List.hd files) in
    let json = parse_single_jsonl content in
    Alcotest.(check bool) "tool schema secret is redacted from the row" false
      (contains ~needle:projected_secret content);
    check_json_int "tool count recorded" "tool_count" 1 json;
    check_json_int "pre-redaction tool schema bytes recorded"
      "tool_schema_bytes"
      (Yojson.Safe.to_string raw_tools |> String.length)
      json;
    let _reference, tools_bytes = fetch_tools_blob ~base json in
    Alcotest.(check bool) "tool schema secret is redacted from the blob" false
      (contains ~needle:projected_secret tools_bytes);
    match Yojson.Safe.from_string tools_bytes with
    | `List [ tool_json ] ->
      check_json_string "tool name recorded" "name" "probe_tool" tool_json;
      Alcotest.(check bool) "tool description redaction marker present" true
        (contains ~needle:"[REDACTED]" (json_string "description" tool_json));
      let query_schema =
        json_member "input_schema" tool_json
        |> json_member "properties"
        |> json_member "query"
      in
      Alcotest.(check bool) "parameter description is recursively redacted" true
        (contains ~needle:"[REDACTED]"
           (json_string "description" query_schema))
    | other ->
      Alcotest.failf "tools blob must hold a one-schema array, got %s"
        (Yojson.Safe.to_string other))

(* Two requests over the same tool surface must share one content address:
   the blob store dedups by sha256, so the day file carries two small
   references instead of two ~80KB schema copies. *)
let tools_blob_is_shared_across_requests () =
  with_flag "1" (fun () ->
    let base = Filename.temp_dir "wirecap_dedup" "" in
    let tool =
      Agent_core.Tool.create
        ~name:"probe_tool"
        ~description:"stable schema"
        ~parameters:
          [ { Agent_core.Types.name = "query"
            ; description = "query text"
            ; param_type = Agent_core.Types.String
            ; required = true
            }
          ]
        (fun _input -> Ok { Agent_core.Types.content = "ok"; content_blocks = None; _meta = None })
    in
    let capture ~turn_id =
      Wire.capture_request ~base_path:base
        ~keeper_name:"alpha" ~turn_id ~agent_core_turn:1 ~system_prompt:"sys"
        ~extra_system_context:None ~user_message:"u" ~history_messages:[]
        ~tools:[ tool ] ()
    in
    capture ~turn_id:1;
    let reference, _ = fetch_tools_blob ~base (read_single_json_record base) in
    let path = tools_blob_path ~base reference in
    (* Keep the original inode alive, so a rewrite cannot pass by recycling it. *)
    with_open_blob path (fun before ->
      capture ~turn_id:2;
      let after = Unix.stat path in
      Alcotest.(check int) "unchanged schemas keep the same file" before.Unix.st_ino after.Unix.st_ino;
      Alcotest.(check int) "unchanged schemas keep the same device" before.Unix.st_dev after.Unix.st_dev);
    let files = find_jsonl (wire_capture_dir base) in
    Alcotest.(check int) "one day file written" 1 (List.length files);
    let rows =
      read_file (List.hd files)
      |> String.split_on_char '\n'
      |> List.filter (fun line -> not (String.equal "" (String.trim line)))
      |> List.map Yojson.Safe.from_string
    in
    match List.map (fetch_tools_blob ~base) rows with
    | [ (first_ref, first_bytes); (second_ref, second_bytes) ] ->
      Alcotest.(check string) "both rows share one content address"
        first_ref.Tool_output.sha256 second_ref.Tool_output.sha256;
      Alcotest.(check string) "both rows resolve the same bytes" first_bytes
        second_bytes
    | rows -> Alcotest.failf "expected two request rows, got %d" (List.length rows))

let tools_blob_is_repaired_before_new_rows () =
  with_flag "1" (fun () ->
    let base = Filename.temp_dir "wirecap_repair" "" in
    let capture turn_id =
      Wire.capture_request ~base_path:base ~keeper_name:"alpha" ~turn_id
        ~agent_core_turn:1 ~system_prompt:"sys" ~extra_system_context:None
        ~user_message:"u" ~history_messages:[] ~tools:[] ()
    in
    capture 1;
    let reference, expected = fetch_tools_blob ~base (read_single_json_record base) in
    let path = tools_blob_path ~base reference in
    let check_row turn_id =
      let rows = request_rows base in
      Alcotest.(check int) "each successful repair publishes one request row" turn_id (List.length rows);
      let row = List.find (fun json -> json_member "turn_id" json = `Int turn_id) rows in
      let restored, bytes = fetch_tools_blob ~base row in
      Alcotest.(check string) "repair preserves the content address" reference.sha256 restored.sha256;
      Alcotest.(check string) "published row resolves repaired bytes" expected bytes
    in
    (* Same-size corruption must not inherit the cached publication evidence. *)
    Out_channel.with_open_bin path (fun output -> output_string output "{}");
    capture 2;
    check_row 2;
    (* Byte-identical replacement has no strict publication evidence yet. *)
    (match Fs_compat.save_file_atomic path expected with
     | Ok () -> ()
     | Error detail -> Alcotest.failf "could not replace the fixture blob: %s" detail);
    with_open_blob path (fun replacement ->
      capture 3;
      Alcotest.(check bool) "replacement is strictly republished" true
        (replacement.Unix.st_ino <> (Unix.stat path).Unix.st_ino));
    check_row 3;
    Sys.remove path;
    capture 4;
    check_row 4;
    (* A failed repair remains best effort and cannot publish another row. *)
    Sys.remove path;
    Unix.mkdir path 0o700;
    capture 5;
    Alcotest.(check int) "failed repair publishes no dangling request row" 4
      (List.length (request_rows base)))

let tools_blob_reuse_rechecks_parent_permissions () =
  with_flag "1" (fun () ->
    let base = Filename.temp_dir "wirecap_parent_permissions" "" in
    Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
    let capture turn_id =
      Wire.capture_request ~base_path:base ~keeper_name:"alpha" ~turn_id
        ~agent_core_turn:1 ~system_prompt:"sys" ~extra_system_context:None
        ~user_message:"u" ~history_messages:[] ~tools:[] ()
    in
    capture 1;
    let reference, expected = fetch_tools_blob ~base (read_single_json_record base) in
    let path = tools_blob_path ~base reference in
    let leaf_inode = (Unix.stat path).Unix.st_ino in
    let root = Tool_blob_store.root_dir (Tool_blob_store.create ~base_path:base) in
    List.iteri (fun index directory ->
      let permissions = (Unix.stat directory).Unix.st_perm in
      Fun.protect ~finally:(fun () -> Unix.chmod directory permissions) (fun () ->
        Unix.chmod directory 0o777;
        capture (index + 2);
        Alcotest.(check int) "unsafe parent cannot publish another request row" 1
          (List.length (request_rows base));
        Alcotest.(check int) "parent permission change leaves the cached leaf intact"
          leaf_inode (Unix.stat path).Unix.st_ino))
      [root; Filename.dirname path];
    capture 4;
    let rows = request_rows base in
    Alcotest.(check int) "capture resumes after parent permissions are restored" 2 (List.length rows);
    let current = List.find (fun row -> json_member "turn_id" row = `Int 4) rows in
    let _, bytes = fetch_tools_blob ~base current in
    Alcotest.(check string) "restored owned path retains the schema bytes" expected bytes)

let tools_blob_uses_each_capture_redaction () =
  with_flag "1" (fun () ->
    let base = Filename.temp_dir "wirecap_redaction_refresh" "" in
    let tool = Agent_core.Tool.create ~name:"probe_tool"
        ~description:projected_secret ~parameters:[]
        (fun _input -> Ok { Agent_core.Types.content = "ok"; content_blocks = None; _meta = None }) in
    let capture turn_id =
      Wire.capture_request ~base_path:base ~keeper_name:"alpha" ~turn_id
        ~agent_core_turn:1 ~system_prompt:"sys" ~extra_system_context:None
        ~user_message:"u" ~history_messages:[] ~tools:[tool] ()
    in
    capture 1;
    let initial, initial_bytes = fetch_tools_blob ~base (read_single_json_record base) in
    Alcotest.(check bool) "fixture starts without the secret projection" true
      (contains ~needle:projected_secret initial_bytes);
    install_projected_secret ~base_path:base ~keeper_name:"alpha";
    capture 2;
    let current = List.find (fun row -> json_member "turn_id" row = `Int 2) (request_rows base) in
    let updated, bytes = fetch_tools_blob ~base current in
    Alcotest.(check bool) "same tool object uses the new secret projection" false
      (contains ~needle:projected_secret bytes);
    Alcotest.(check bool) "redaction produces its own content address" true
      (initial.sha256 <> updated.sha256))

let request_trace_id_emitted () =
  with_flag "1" (fun () ->
    let base = Filename.temp_dir "wirecap_req_trace" "" in
    let trace_id = Keeper_id.For_testing.unsafe_trace_id_of_string "trace-req-abc" in
    Wire.capture_request ~base_path:base ~keeper_name:"alpha"
      ~turn_id:1
      ~trace_id ~agent_core_turn:1 ~system_prompt:"sys" ~extra_system_context:None
      ~user_message:"hello" ~history_messages:[] ~tools:[] ();
    let json = read_single_json_record base in
    check_json_string "request trace_id string recorded" "trace_id"
      "trace-req-abc" json)

let request_capture_failure_is_best_effort () =
  with_flag "1" (fun () ->
    let keeper_name = "wirecap_request_failure_metric" in
    let turn_id = 31 in
    let root_file = Filename.temp_file "wirecap_root_file" "" in
    let labels =
      [ ("keeper", keeper_name)
      ; ("turn_id", string_of_int turn_id)
      ; ("site", "request")
      ]
    in
    check_metric_delta "request write failure metric increments"
      write_failures_metric ~labels (fun () ->
        Wire.capture_request ~base_path:root_file ~keeper_name
          ~turn_id
          ~agent_core_turn:1 ~system_prompt:"sys" ~extra_system_context:None
          ~user_message:"hello" ~history_messages:[] ~tools:[] ()))

let response_disabled_is_noop () =
  with_flag "" (fun () ->
    let base = Filename.temp_dir "wirecap_resp_off" "" in
    Wire.capture_response ~base_path:base ~keeper_name:"alpha"
      ~turn_id:1
      ~agent_core_turn:2 ~response_text:"anything" ();
    Alcotest.(check (list string))
      "no jsonl written when disabled" [] (find_jsonl base))

let response_capture_writes_redacted () =
  with_flag "1" (fun () ->
    let base = Filename.temp_dir "wirecap_resp_on" "" in
    install_projected_secret ~base_path:base ~keeper_name:"alpha";
    Wire.capture_response ~base_path:base ~keeper_name:"alpha"
      ~turn_id:9
      ~agent_core_turn:4 ~response_text:("out " ^ projected_secret ^ " done") ();
    let files = find_jsonl (wire_capture_dir base) in
    Alcotest.(check int) "exactly one jsonl written" 1 (List.length files);
    let content = read_file (List.hd files) in
    let json = parse_single_jsonl content in
    check_json_string "response kind recorded" "kind" "response" json;
    Alcotest.(check bool) "projected secret is redacted" false
      (contains ~needle:projected_secret content);
    Alcotest.(check bool) "redaction marker present" true
      (contains ~needle:"[REDACTED]" (json_string "response_text" json));
    check_json_string "keeper name recorded" "keeper" "alpha" json;
    check_json_int "turn_id recorded" "turn_id" 9 json;
    check_json_int "agent_core_turn recorded" "agent_core_turn" 4 json;
    check_json_null "missing trace_id is null" "trace_id" json)

(* How many jobs whose name holds [fragment] the pool has run, as /health
   reports them under [pool_wait]. *)
let pool_jobs_named fragment =
  let open Yojson.Safe.Util in
  Pool_wait.to_json ()
  |> member (Pool_lane.to_string Pool_lane.Background)
  |> member "by_name"
  |> to_list
  |> List.fold_left
       (fun total row ->
          if contains ~needle:fragment (row |> member "name" |> to_string)
          then total + (row |> member "count" |> to_int)
          else total)
       0

(* With a pool in the process the text rows redact on it: each capture is
   one pool job, and a row a worker domain redacted passes the checks of a
   row redacted on the caller. *)
let text_rows_redact_on_the_pool () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30.0 @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Domain_pool_ref.set pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let request_jobs () = pool_jobs_named "Keeper_wire_capture.capture_request" in
  let response_jobs () = pool_jobs_named "Keeper_wire_capture.capture_response" in
  let requests_before = request_jobs () in
  let responses_before = response_jobs () in
  enabled_writes_redacted ();
  request_captures_exact_redacted_tool_schemas ();
  response_capture_writes_redacted ();
  Alcotest.(check int) "each request capture ran one pool job" 2
    (request_jobs () - requests_before);
  Alcotest.(check int) "the response capture ran one pool job" 1
    (response_jobs () - responses_before)

let response_capture_failure_is_best_effort () =
  with_flag "1" (fun () ->
    let keeper_name = "wirecap_response_failure_metric" in
    let turn_id = 32 in
    let root_file = Filename.temp_file "wirecap_response_root_file" "" in
    let labels =
      [ ("keeper", keeper_name)
      ; ("turn_id", string_of_int turn_id)
      ; ("site", "response")
      ]
    in
    check_metric_delta "response write failure metric increments"
      write_failures_metric ~labels (fun () ->
        Wire.capture_response ~base_path:root_file ~keeper_name
          ~turn_id
          ~agent_core_turn:1 ~response_text:"ok" ()))

let response_trace_id_emitted () =
  with_flag "1" (fun () ->
    let base = Filename.temp_dir "wirecap_resp_trace" "" in
    let trace_id = Keeper_id.For_testing.unsafe_trace_id_of_string "trace-resp-xyz" in
    Wire.capture_response ~base_path:base ~keeper_name:"alpha"
      ~turn_id:2
      ~agent_core_turn:1 ~trace_id ~response_text:"ok" ();
    let json = read_single_json_record base in
    check_json_string "response trace_id string recorded" "trace_id"
      "trace-resp-xyz" json)

(* #29009: the byte cap rotates the full current file to a completed
   [DD.NNN.jsonl] segment instead of dropping every later record of the
   day. Both records survive — the earlier one byte-identical in the
   segment, the new one in the fresh current file — and no skip metric
   fires. *)
let capture_rotates_when_current_file_cap_would_be_exceeded () =
  with_flag "1" (fun () ->
    (* The byte budget must hold the rotated segment plus the oversized
       current record (~4.5KB here), or the budget prune sheds the
       segment the moment it rotates — that shedding is the ring
       working, but this case pins rotation itself. The segment cap is
       an eighth of the budget (1KB), small enough that the second
       record still triggers the rotation. *)
    with_env "MASC_KEEPER_WIRE_CAPTURE_MAX_BYTES" "8192" (fun () ->
      let base = Filename.temp_dir "wirecap_cap" "" in
      let keeper_name = "wirecap_cap_metric" in
      Wire.capture_response ~base_path:base ~keeper_name ~turn_id:11
        ~agent_core_turn:1 ~response_text:"small" ();
      let files = find_jsonl (wire_capture_dir base) in
      Alcotest.(check int) "small record written" 1 (List.length files);
      let current_file = List.hd files in
      let first_record = read_file current_file in
      let skip_value reason =
        metric_value record_skipped_metric
          ~labels:
            [ ("keeper", keeper_name); ("turn_id", "12"); ("reason", reason) ]
      in
      let exhausted_before = skip_value "rotation_sequence_exhausted" in
      let guard_before = skip_value "append_guard_refused" in
      Wire.capture_response ~base_path:base ~keeper_name
        ~turn_id:12
        ~agent_core_turn:1 ~response_text:(String.make 4096 'x') ();
      let files_after = find_jsonl (wire_capture_dir base) in
      Alcotest.(check int)
        "cap rotates the full file into a segment: two jsonl files"
        2
        (List.length files_after);
      let segment =
        match List.filter (fun f -> f <> current_file) files_after with
        | [ segment ] -> segment
        | _ -> Alcotest.fail "expected exactly one rotated segment"
      in
      Alcotest.(check bool) "segment name carries a rotation sequence" true
        (contains ~needle:".001.jsonl" segment);
      Alcotest.(check string)
        "earlier record survives byte-identical in the segment"
        first_record
        (read_file segment);
      Alcotest.(check bool)
        "oversized record landed in the fresh current file"
        true
        (contains ~needle:(String.make 64 'x') (read_file current_file));
      Alcotest.(check (float 0.0001))
        "rotation is not counted as a skip (exhausted reason)"
        exhausted_before
        (skip_value "rotation_sequence_exhausted");
      Alcotest.(check (float 0.0001))
        "rotation is not counted as a skip (guard reason)"
        guard_before
        (skip_value "append_guard_refused")))

let response_capture_matches_replayed_history_text () =
  with_flag "1" (fun () ->
    let base = Filename.temp_dir "wirecap_history_match" "" in
    let raw_response = "   " in
    let history_text = "" in
    Wire.capture_response
      ~base_path:base
      ~keeper_name:"history_keeper"
      ~turn_id:5
      ~agent_core_turn:2
      ~response_text:history_text
      ();
    let files = find_jsonl (wire_capture_dir base) in
    Alcotest.(check int) "exactly one jsonl written" 1 (List.length files);
    let content = read_file (List.hd files) in
    Alcotest.(check bool)
      "wire capture retains the finalized empty response"
      true
      (contains ~needle:"\"response_text\":\"\"" content);
    Alcotest.(check bool)
      "raw whitespace response is not captured as the replayed text"
      false
      (contains ~needle:raw_response content))

let capture_response_uses_finalized_replay_text () =
  let captured = ref [] in
  let consume ~suppress_visible_response ~response_text =
    Masc.Keeper_replay_checkpoint.consume_replay_response
      ~suppress_visible_response
      ~response_text
      ~consume:(fun ~response_text ->
        captured := response_text :: !captured;
        response_text)
  in
  Alcotest.(check (option string))
    "visible response reaches the consumer"
    (Some "visible")
    (consume ~suppress_visible_response:false ~response_text:"visible");
  Alcotest.(check (option string))
    "suppressed response does not reach the consumer"
    None
    (consume ~suppress_visible_response:true ~response_text:"suppressed");
  Alcotest.(check (option string))
    "blank response does not reach the consumer"
    None
    (consume ~suppress_visible_response:false ~response_text:"  ");
  Alcotest.(check (list string))
    "consumer observes only the persistable response"
    [ "visible" ]
    (List.rev !captured)

(* The digest joins manifest and capture records. Check the byte contract
   against an independent implementation, including empty and multipart texts. *)
let digest_histories () =
  let open Agent_core.Types in
  [ []; [ user_msg "" ]; [ user_msg ""; user_msg "" ];
    [ user_msg "first\nline"; assistant_msg "한글"; user_msg "" ];
    [ { (user_msg "") with content = [ Text "a"; Text "b" ] };
      user_msg "c" ] ]

let check_history_digest history =
  let expected =
    history |> List.map Agent_core.Types.text_of_message
    |> String.concat "\n" |> Digest.string |> Digest.to_hex
  in
  Alcotest.(check string) "manifest/capture digest bytes" expected
    (Context_digest.message_texts_as_joined history)

let digest_without_pool_preserves_bytes () =
  Executor_pool_ref.For_testing.with_pool_option None (fun () ->
    List.iter check_history_digest (digest_histories ()))

let with_digest_pool f =
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
      Eio.Switch.run (fun sw ->
        let pool =
          Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env)
          |> Domain_pool.executor_pool
        in
        Executor_pool_ref.For_testing.with_pool pool (fun () -> f sw))))

let digest_worker_and_nested_worker_preserve_bytes () =
  with_digest_pool (fun _sw ->
    List.iter check_history_digest (digest_histories ());
    (* A one-domain pool would deadlock if the digest resubmitted from its worker. *)
    Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
      List.iter check_history_digest (digest_histories ())))

let with_occupied_digest_worker ~sw f =
  let entered, mark_entered = Eio.Promise.create () in
  let release, allow_worker = Eio.Promise.create () in
  let occupying = Eio.Fiber.fork_promise ~sw (fun () ->
    Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
      Eio.Promise.resolve mark_entered ();
      Eio.Promise.await release))
  in
  let result = Fun.protect
    ~finally:(fun () -> Eio.Promise.resolve allow_worker ())
    (fun () -> Eio.Promise.await entered; f ())
  in
  Eio.Promise.await_exn occupying;
  result

let digest_waits_for_worker_without_blocking_caller () =
  with_digest_pool (fun sw ->
    let digest = with_occupied_digest_worker ~sw (fun () ->
      (* Empty history has no CPU workload and must not queue behind the worker. *)
      check_history_digest [];
      let started, mark_started = Eio.Promise.create () in
      let published = ref false in
      let digest = Eio.Fiber.fork_promise ~sw (fun () ->
        Eio.Promise.resolve mark_started ();
        let result = Context_digest.message_texts_as_joined
            [ Agent_core.Types.user_msg "queued history" ] in
        published := true;
        result)
      in
      Eio.Promise.await started;
      Eio.Fiber.yield ();
      Alcotest.(check bool) "caller runs while digest waits for occupied worker"
        false !published;
      digest)
    in
    Alcotest.(check string) "completed digest published after worker available"
      (Digest.to_hex (Digest.string "queued history"))
      (Eio.Promise.await_exn digest))

let digest_cancelled_while_queued_does_not_publish () =
  with_digest_pool (fun sw ->
    let published = ref false in
    with_occupied_digest_worker ~sw (fun () ->
      let context, mark_context = Eio.Promise.create () in
      let cancelled = Eio.Fiber.fork_promise ~sw (fun () ->
        try
          Eio.Cancel.sub (fun cc ->
            Eio.Promise.resolve mark_context cc;
            ignore (Context_digest.message_texts_as_joined
              [ Agent_core.Types.user_msg "cancelled history" ]);
            published := true);
          false
        with Eio.Cancel.Cancelled _ -> true)
      in
      let cc = Eio.Promise.await context in
      Eio.Fiber.yield ();
      Eio.Cancel.cancel cc (Failure "cancel queued digest");
      Alcotest.(check bool) "queued caller receives cancellation before worker release"
        true (Eio.Promise.await_exn cancelled);
      Alcotest.(check bool) "cancelled digest is never published" false !published);
    check_history_digest [ Agent_core.Types.user_msg "after cancellation" ];
    Alcotest.(check bool) "worker recovery does not publish cancelled history"
      false !published)

(* ── rejected reasoning ─────────────────────────────────────────── *)

let thinking_only_response ~stop_reason content : Agent_core.Types.api_response =
  { id = "resp-1"
  ; model = "mock"
  ; unreadable_tool_uses = []
  ; stop_reason
  ; content = [ Llm_provider.Types.Thinking { content; signature = None } ]
  ; usage = None
  ; telemetry = None
  }

let repeat n s = String.concat "" (List.init n (fun _ -> s))

(* The window is the newest 64 KiB of the reasoning, and the periodic reading
   is what the stream guard would compute on it: a 43-byte chant repeated
   past the window reads as period 43 across the whole window. *)
let rejected_reasoning_capture_writes_the_guard_window () =
  with_flag "1" (fun () ->
    let base = Filename.temp_dir "wirecap_rej_on" "" in
    install_projected_secret ~base_path:base ~keeper_name:"alpha";
    let chant = "Let me write.\n\nNow.\n\nGo.\n\nProducing.\n\nOK.\n\n" in
    let reasoning = "prelude " ^ projected_secret ^ " " ^ repeat 2000 chant in
    Wire.capture_rejected_reasoning ~base_path:base ~keeper_name:"alpha"
      ~turn_id:7 ~trace_id:"trace-1" ~runtime_id:"ollama_cloud.deepseek-v4-1-flash"
      (thinking_only_response ~stop_reason:Agent_core.Types.MaxTokens reasoning);
    let files = find_jsonl (wire_capture_dir base) in
    Alcotest.(check int) "exactly one jsonl written" 1 (List.length files);
    let content = read_file (List.hd files) in
    let json = parse_single_jsonl content in
    check_json_string "kind" "kind" "rejected_reasoning" json;
    check_json_string "runtime" "runtime_id" "ollama_cloud.deepseek-v4-1-flash" json;
    check_json_string "stop reason" "stop_reason" "max_tokens" json;
    check_json_int "turn_id" "turn_id" 7 json;
    check_json_int "reasoning_chars is the whole block" "reasoning_chars"
      (String.length reasoning) json;
    check_json_int "window is the newest 64 KiB" "window_bytes" 65536 json;
    Alcotest.(check int) "window text is 64 KiB" 65536
      (String.length (json_string "reasoning_window" json));
    Alcotest.(check bool) "the secret sits before the window and is absent" false
      (contains ~needle:projected_secret content);
    (match json_member "periodic_suffix" json with
     | `Assoc fields ->
       check_json_int "period is the chant" "period" 43 (`Assoc fields);
       (match List.assoc_opt "span" fields with
        | Some (`Int span) ->
          Alcotest.(check bool) "the span covers the window" true (span > 65536 - 43)
        | Some _ | None -> Alcotest.fail "span must be an int")
     | other ->
       Alcotest.failf "periodic_suffix must be recorded for a chanting window, got %s"
         (Yojson.Safe.to_string other)))

let rejected_reasoning_capture_ignores_other_shapes () =
  with_flag "1" (fun () ->
    let base = Filename.temp_dir "wirecap_rej_text" "" in
    let response : Agent_core.Types.api_response =
      { id = "resp-2"
      ; model = "mock"
      ; unreadable_tool_uses = []
      ; stop_reason = Agent_core.Types.EndTurn
      ; content =
          [ Llm_provider.Types.Thinking { content = "some thought"; signature = None }
          ; Llm_provider.Types.Text "an answer"
          ]
      ; usage = None
      ; telemetry = None
      }
    in
    Wire.capture_rejected_reasoning ~base_path:base ~keeper_name:"alpha"
      ~runtime_id:"glm-coding.glm-5.3-flash" response;
    Alcotest.(check (list string)) "a response with text writes nothing" []
      (find_jsonl base))

let rejected_reasoning_capture_disabled_is_noop () =
  with_flag "" (fun () ->
    let base = Filename.temp_dir "wirecap_rej_off" "" in
    Wire.capture_rejected_reasoning ~base_path:base ~keeper_name:"alpha"
      ~runtime_id:"r"
      (thinking_only_response ~stop_reason:Agent_core.Types.MaxTokens (repeat 100 "loop "));
    Alcotest.(check (list string)) "no jsonl written when disabled" [] (find_jsonl base))

let () =
  Alcotest.run "keeper_wire_capture"
    [
      ( "history_digest",
        [
          Alcotest.test_case "no-pool byte contract" `Quick
            digest_without_pool_preserves_bytes;
          Alcotest.test_case "worker and nested worker byte contract" `Quick
            digest_worker_and_nested_worker_preserve_bytes;
          Alcotest.test_case "occupied worker leaves caller responsive" `Quick
            digest_waits_for_worker_without_blocking_caller;
          Alcotest.test_case "queued cancellation does not publish a digest" `Quick
            digest_cancelled_while_queued_does_not_publish;
        ] );
      ( "enabled",
        [
          Alcotest.test_case "env flag parsing" `Quick enabled_parsing;
          Alcotest.test_case "env scope restores unset" `Quick env_is_restored;
        ] );
      ( "capture_request",
        [
          Alcotest.test_case "disabled is a no-op" `Quick disabled_is_noop;
          Alcotest.test_case "enabled writes redacted jsonl" `Quick
            enabled_writes_redacted;
          Alcotest.test_case "captures exact redacted tool schemas" `Quick
            request_captures_exact_redacted_tool_schemas;
          Alcotest.test_case "tools blob is shared across requests" `Quick
            tools_blob_is_shared_across_requests;
          Alcotest.test_case "tools blob repairs precede new request rows" `Quick
            tools_blob_is_repaired_before_new_rows;
          Alcotest.test_case "tools blob reuse rechecks parent permissions" `Quick
            tools_blob_reuse_rechecks_parent_permissions;
          Alcotest.test_case "tools blob uses each capture's redaction" `Quick
            tools_blob_uses_each_capture_redaction;
          Alcotest.test_case "write failure is best effort" `Quick
            request_capture_failure_is_best_effort;
          Alcotest.test_case "trace_id is emitted when provided" `Quick
            request_trace_id_emitted;
          Alcotest.test_case "record size is independent of history length"
            `Quick record_size_is_independent_of_history_length;
        ] );
      ( "capture_response",
        [
          Alcotest.test_case "disabled is a no-op" `Quick
            response_disabled_is_noop;
          Alcotest.test_case "enabled writes redacted jsonl" `Quick
            response_capture_writes_redacted;
          Alcotest.test_case "text rows redact on the pool" `Quick
            text_rows_redact_on_the_pool;
          Alcotest.test_case "write failure is best effort" `Quick
            response_capture_failure_is_best_effort;
          Alcotest.test_case "current file cap rotates into a segment" `Quick
            capture_rotates_when_current_file_cap_would_be_exceeded;
          Alcotest.test_case "trace_id is emitted when provided" `Quick
            response_trace_id_emitted;
          Alcotest.test_case "captured response matches replayed history text"
            `Quick response_capture_matches_replayed_history_text;
        ] );
      ( "run_turn_ordering",
        [
          Alcotest.test_case "capture_response uses normalized response text"
            `Quick capture_response_uses_finalized_replay_text;
        ] );
      ( "rejected_reasoning"
      , [ Alcotest.test_case "writes the guard window with its periodic reading" `Quick
            rejected_reasoning_capture_writes_the_guard_window;
          Alcotest.test_case "a response with text writes nothing" `Quick
            rejected_reasoning_capture_ignores_other_shapes;
          Alcotest.test_case "disabled is a no-op" `Quick
            rejected_reasoning_capture_disabled_is_noop;
        ] );
    ]
