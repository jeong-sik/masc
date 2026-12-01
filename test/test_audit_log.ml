open Alcotest
open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_audit_log_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else
        Unix.unlink path
  in
  try rm dir with _ -> ()

let assoc_key_count key = function
  | `Assoc fields ->
      List.length (List.filter (fun (field, _) -> String.equal field key) fields)
  | _ -> 0

let test_non_public_details_deduplicate_canonical_keys () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      Audit_log.log_non_public_tool_call config ~agent_id:"codex"
        ~tool_name:"masc_status" ~success:true ~error_msg:None
        ~details:
          (`Assoc
             [
               ("surface", `String "overridden");
               ("tool_name", `String "wrong_name");
               ("source", `String "unit_test");
             ])
        ();
      let entry =
        match Audit_log.read_entries ~n:10 config with
        | [ entry ] -> entry
        | _ -> fail "expected one audit entry"
      in
      check string "canonical surface wins" "non_public"
        Yojson.Safe.Util.(entry.details |> member "surface" |> to_string);
      check string "canonical tool name wins" "masc_status"
        Yojson.Safe.Util.(entry.details |> member "tool_name" |> to_string);
      check int "surface appears once" 1 (assoc_key_count "surface" entry.details);
      check int "tool_name appears once" 1
        (assoc_key_count "tool_name" entry.details);
      check string "keeps non-canonical fields" "unit_test"
        Yojson.Safe.Util.(entry.details |> member "source" |> to_string))

let entry ~timestamp ~agent_id ~action ~outcome =
  {
    Audit_log.timestamp;
    agent_id;
    action;
    details = `Null;
    outcome;
    trace_id = None;
  }

let test_audit_events_filter_severity_before_paging () =
  let entries =
    [
      entry ~timestamp:1.0 ~agent_id:"keeper-a" ~action:Audit_log.AuthFailure
        ~outcome:(Audit_log.Failure "bad token");
      entry ~timestamp:2.0 ~agent_id:"keeper-b" ~action:Audit_log.AuthSuccess
        ~outcome:Audit_log.Success;
      entry ~timestamp:3.0 ~agent_id:"keeper-c" ~action:Audit_log.AuthSuccess
        ~outcome:Audit_log.Success;
    ]
  in
  let json =
    Audit_log.audit_events_response_json ~severity:"error" ~limit:2 entries
  in
  let open Yojson.Safe.Util in
  check int "one error survives paging" 1 (json |> member "count" |> to_int);
  let rows = json |> member "entries" |> to_list in
  check int "one row" 1 (List.length rows);
  let row = List.hd rows in
  check string "older error retained" "keeper-a" (row |> member "actor" |> to_string);
  check string "severity" "error" (row |> member "severity" |> to_string)

(* [read_entries] decodes rows during the read. The reader calls its
   projection newest-first while returning the rows oldest-first, so the
   caller-visible order is what needs pinning; the rate-limited corrupt-entry
   logging stays out of the projection precisely so it cannot follow the scan
   direction. *)
let test_read_entries_is_chronological_and_drops_corrupt_rows () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      List.iter
        (fun ts ->
          Audit_log.append_entry config
            (entry ~timestamp:ts ~agent_id:(Printf.sprintf "keeper-%.0f" ts)
               ~action:Audit_log.AuthSuccess ~outcome:Audit_log.Success))
        [ 100.0; 200.0; 300.0 ];
      (* Well-formed JSON that is not a decodable audit entry: it survives the
         reader's own malformed-row filter and must be dropped by the decode
         path instead. *)
      let audit_dir =
        Filename.concat (Workspace_utils.masc_dir config) "audit"
      in
      let day_file =
        match Sys.readdir audit_dir with
        | [| month |] ->
          let month_dir = Filename.concat audit_dir month in
          Filename.concat month_dir (Sys.readdir month_dir).(0)
        | _ -> fail "expected exactly one month directory"
      in
      Fs_compat.append_lines day_file ({|{"not":"an audit entry"}|} ^ "\n");
      let entries = Audit_log.read_entries ~n:10 config in
      check (list (float 0.001)) "oldest first"
        [ 100.0; 200.0; 300.0 ]
        (List.map (fun (e : Audit_log.audit_entry) -> e.timestamp) entries);
      check (list string) "agents follow the same order"
        [ "keeper-100"; "keeper-200"; "keeper-300" ]
        (List.map (fun (e : Audit_log.audit_entry) -> e.agent_id) entries))

(* Locate the single day-file the fixtures above write into, so a row the
   decoder rejects can be placed at a chosen position rather than only at the
   end. *)
let sole_audit_day_file config =
  let audit_dir =
    Filename.concat (Workspace_utils.masc_dir config) Audit_log.store_dirname
  in
  match Sys.readdir audit_dir with
  | [| month |] ->
    let month_dir = Filename.concat audit_dir month in
    (match Sys.readdir month_dir with
     | [| day |] -> Filename.concat month_dir day
     | _ -> fail "expected exactly one day file")
  | _ -> fail "expected exactly one month directory"

let append_undecodable_row config label =
  Fs_compat.append_lines
    (sole_audit_day_file config)
    (Printf.sprintf {|{"not":"an audit entry","label":%S}|} label ^ "\n")

let append_entry_at config ts =
  Audit_log.append_entry config
    (entry ~timestamp:ts ~agent_id:"keeper-a" ~action:Audit_log.AuthSuccess
       ~outcome:Audit_log.Success)

let read_timestamps ?n config =
  Audit_log.read_entries ?n config
  |> List.map (fun (e : Audit_log.audit_entry) -> e.Audit_log.timestamp)

(* Position matters. The neighbouring case appends its undecodable row last, so
   a reader that abandoned the scan at the first rejection would still return
   every good entry and pass. Interleaving the rejections leaves such a reader
   holding only what it read before the first one. *)
let test_read_entries_survives_interleaved_undecodable_rows () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      append_entry_at config 100.0;
      append_undecodable_row config "between-100-and-200";
      append_entry_at config 200.0;
      append_undecodable_row config "between-200-and-300";
      append_entry_at config 300.0;
      check (list (float 0.001))
        "every decodable row survives its rejected neighbours, in order"
        [ 100.0; 200.0; 300.0 ]
        (read_timestamps ~n:10 config))

(* [n] is a bound on rows read, not on entries produced, so a window that spans
   a rejected row yields fewer entries than [n]. A reader that kept consuming
   until it had [n] *entries* would return both good rows here. *)
let test_read_entries_window_bounds_rows_read_not_entries_returned () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      append_entry_at config 100.0;
      append_undecodable_row config "inside-the-window";
      append_entry_at config 200.0;
      (* The two newest rows are the rejected one and 200.0. *)
      check (list (float 0.001)) "the window bounds rows read"
        [ 200.0 ]
        (read_timestamps ~n:2 config);
      check (list (float 0.001)) "a window covering everything still drops it"
        [ 100.0; 200.0 ]
        (read_timestamps ~n:10 config))

(* ── Codec round-trip tests ────────────────────────────────────────── *)

let action_roundtrip label action expected_wire =
  let wire = Audit_log.action_to_string action in
  check string (label ^ " encode") expected_wire wire;
  let decoded = Audit_log.string_to_action wire in
  (* Compare via re-encoding because [action] has no [equal] deriving *)
  check string (label ^ " round-trip") wire (Audit_log.action_to_string decoded)

let test_codec_roundtrip_simple_actions () =
  action_roundtrip "ClaimTask" Audit_log.ClaimTask "claim_task";
  action_roundtrip "StartTask" Audit_log.StartTask "start_task";
  action_roundtrip "DoneTask" Audit_log.DoneTask "done_task";
  action_roundtrip "CancelTask" Audit_log.CancelTask "cancel_task";
  action_roundtrip "ReleaseTask" Audit_log.ReleaseTask "release_task";
  action_roundtrip "Broadcast" Audit_log.Broadcast "broadcast";
  action_roundtrip "Suspend" Audit_log.Suspend "suspend";
  action_roundtrip "AuthSuccess" Audit_log.AuthSuccess "auth_success";
  action_roundtrip "AuthFailure" Audit_log.AuthFailure "auth_failure";
  action_roundtrip "CircuitOpen" Audit_log.CircuitOpen "circuit_open";
  action_roundtrip "CircuitClose" Audit_log.CircuitClose "circuit_close";
  action_roundtrip "SearchRefinement" Audit_log.SearchRefinement "search_refinement";
  action_roundtrip "RuntimeConfigWrite" Audit_log.RuntimeConfigWrite
    "runtime_config_write"

let test_codec_roundtrip_parametric_actions () =
  action_roundtrip "ToolCall"
    (Audit_log.ToolCall "masc_status") "tool_call:masc_status";
  action_roundtrip "ToolCall:colon-in-name"
    (Audit_log.ToolCall "provider:model") "tool_call:provider:model";
  action_roundtrip "GateDecision:allow"
    (Audit_log.GateDecision Audit_log.Gate_allow)
    "gate_decision:allow";
  action_roundtrip "GateDecision:deny"
    (Audit_log.GateDecision Audit_log.Gate_deny)
    "gate_decision:deny";
  action_roundtrip "Custom"
    (Audit_log.Custom "my_event") "custom:my_event";
  action_roundtrip "Custom:colon-in-name"
    (Audit_log.Custom "foo:bar") "custom:foo:bar"

let check_unknown label expected = function
  | Audit_log.Unknown raw -> check string label expected raw
  | action ->
      failf "%s decoded as %s" label (Audit_log.action_to_string action)

let test_codec_unknown_preserves_wire () =
  let decoded = Audit_log.string_to_action "future_action" in
  check_unknown "unknown bare" "future_action" decoded;
  check string "unknown bare re-encoded" "future_action"
    (Audit_log.action_to_string decoded);
  let decoded_tagged = Audit_log.string_to_action "unknown_tag:payload" in
  check_unknown "unknown tagged" "unknown_tag:payload" decoded_tagged;
  check string "unknown tagged re-encoded" "unknown_tag:payload"
    (Audit_log.action_to_string decoded_tagged)

let test_codec_empty_payload () =
  (* Edge: colon at end means empty payload *)
  let decoded = Audit_log.string_to_action "custom:" in
  check string "empty Custom payload" "custom:" (Audit_log.action_to_string decoded);
  let decoded_tc = Audit_log.string_to_action "tool_call:" in
  check string "empty ToolCall payload" "tool_call:" (Audit_log.action_to_string decoded_tc)

(* The dashboard runtime.toml write logs a RuntimeConfigWrite
   action. Lock the operator-facing event projection: kind/summary/target must
   surface the config path (not the body, which can carry provider secrets).
   Severity must be "warn" even on success: a runtime.toml write rewrites global
   keeper routing (highest-risk surface), so it must rank above routine info
   events in a severity-filtered audit scan. Without this assertion a wildcard
   refactor in [audit_severity] could silently demote it to "info". *)
let test_runtime_config_write_event_projection () =
  let entry : Audit_log.audit_entry =
    {
      timestamp = 1_700_000_000.0;
      agent_id = "operator";
      action = Audit_log.RuntimeConfigWrite;
      details =
        `Assoc
          [
            ("path", `String "/x/config/runtime.toml");
            ("bytes", `Int 100);
            ("lines", `Int 5);
          ];
      outcome = Audit_log.Success;
      trace_id = None;
    }
  in
  let json = Audit_log.audit_event_json entry in
  let field key =
    match json with
    | `Assoc fields -> (
        match List.assoc_opt key fields with
        | Some (`String v) -> v
        | _ -> failf "missing string field %s" key)
    | _ -> failf "audit_event_json is not an object"
  in
  check string "kind" "runtime_config_write" (field "kind");
  check string "summary" "runtime.toml updated: /x/config/runtime.toml"
    (field "summary");
  check string "target" "/x/config/runtime.toml" (field "target");
  check string "severity" "warn" (field "severity")

let test_runtime_config_write_assignment_projection () =
  let entry : Audit_log.audit_entry =
    {
      timestamp = 1_700_000_001.0;
      agent_id = "dashboard";
      action = Audit_log.RuntimeConfigWrite;
      details =
        `Assoc
          [
            ("path", `String "/x/config/runtime.toml");
            ("operation", `String "assignment");
            ("keeper_name", `String "verifier");
            ("runtime_id", `String "ollama_cloud.deepseek-v4-flash");
            ("cleared", `Bool false);
            ("bytes", `Int 18783);
            ("lines", `Int 464);
          ];
      outcome = Audit_log.Success;
      trace_id = None;
    }
  in
  let json = Audit_log.audit_event_json entry in
  let field key =
    match json with
    | `Assoc fields -> (
        match List.assoc_opt key fields with
        | Some (`String v) -> v
        | _ -> failf "missing string field %s" key)
    | _ -> failf "audit_event_json is not an object"
  in
  check string "summary"
    "runtime.toml assignment updated: verifier -> ollama_cloud.deepseek-v4-flash"
    (field "summary");
  check string "target" "/x/config/runtime.toml" (field "target");
  check string "severity" "warn" (field "severity")

let test_runtime_config_write_routing_list_projection () =
  let entry : Audit_log.audit_entry =
    {
      timestamp = 1_700_000_002.0;
      agent_id = "dashboard";
      action = Audit_log.RuntimeConfigWrite;
      details =
        `Assoc
          [
            ("path", `String "/x/config/runtime.toml");
            ("operation", `String "routing");
            ("lane", `String "media_failover");
            ("runtime_ids", `List [ `String "rt-a"; `String "rt-b" ]);
            ("cleared", `Bool false);
            ("bytes", `Int 18783);
            ("lines", `Int 464);
          ];
      outcome = Audit_log.Success;
      trace_id = None;
    }
  in
  let json = Audit_log.audit_event_json entry in
  let field key =
    match json with
    | `Assoc fields -> (
        match List.assoc_opt key fields with
        | Some (`String v) -> v
        | _ -> failf "missing string field %s" key)
    | _ -> failf "audit_event_json is not an object"
  in
  check string "summary"
    "runtime.toml routing updated: media_failover -> [rt-a, rt-b]"
    (field "summary");
  check string "target" "/x/config/runtime.toml" (field "target");
  check string "severity" "warn" (field "severity")

(* [read_entries ~n] counts rows, so a caller that filters afterwards cannot
   ask for "the newest n of mine": the audit store holds every agent's actions
   and one busy agent fills any window. The first check pins that; the rest pin
   the filtered read that replaces it. *)
let test_matching_read_counts_matches_not_rows () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      let say agent_id tool =
        Audit_log.log_non_public_tool_call config ~agent_id ~tool_name:tool
          ~success:true ~error_msg:None ()
      in
      say "quiet" "masc_status";
      say "quiet" "masc_tasks";
      for i = 1 to 20 do
        say "busy" (Printf.sprintf "masc_tool_%d" i)
      done;
      let is_quiet (e : Audit_log.audit_entry) = String.equal e.agent_id "quiet" in
      let unfiltered = Audit_log.read_entries ~n:5 config in
      check int "an unfiltered window of 5 holds none of the quiet agent's rows" 0
        (List.length (List.filter is_quiet unfiltered));
      let matched = Audit_log.read_entries_matching ~n:5 ~keep:is_quiet config in
      check int "the filtered read returns every match under the limit" 2
        (List.length matched);
      let bounded =
        Audit_log.read_entries_matching ~n:3
          ~keep:(fun e -> not (is_quiet e))
          config
      in
      check int "n bounds the matches" 3 (List.length bounded);
      let by_actor =
        Audit_log.read_entries_matching ~n:5
          ~keep:(Audit_log.audit_entry_matches ~actor:"quiet")
          config
      in
      check int "the shared predicate selects the same rows" 2
        (List.length by_actor))

(* [since]/[until] are turned into day keys and compared against the day-file
   names [Jsonl_writer] wrote. Formatting those keys separately meant a change
   to the writer's layout would narrow every audit range silently instead of
   failing, so the bound is derived from the writer now (#29358). A row written
   today has to fall inside a window that starts today. *)
let test_day_bounds_match_the_written_day_file () =
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      Audit_log.log_non_public_tool_call
        config
        ~agent_id:"bounded"
        ~tool_name:"masc_status"
        ~success:true
        ~error_msg:None
        ();
      let now = Unix.gettimeofday () in
      let day = 86_400.0 in
      let keep (e : Audit_log.audit_entry) = String.equal e.agent_id "bounded" in
      check
        int
        "a window starting today holds today's row"
        1
        (List.length (Audit_log.read_entries_matching ~n:5 ~since:now ~keep config));
      check
        int
        "a window that ends yesterday holds none of it"
        0
        (List.length
           (Audit_log.read_entries_matching ~n:5 ~until:(now -. day) ~keep config));
      check
        int
        "a window that starts tomorrow holds none of it"
        0
        (List.length
           (Audit_log.read_entries_matching ~n:5 ~since:(now +. day) ~keep config)))
;;

let test_cached_day_file_tracks_appends_replacements_and_truncation () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      let settle () = Unix.sleepf 0.06 in
      let row_json ts agent =
        Printf.sprintf
          {|{"timestamp":%.1f,"agent_id":"%s","action":"auth_success","details":null,"outcome":{"status":"success"}}|}
          ts agent
      in
      append_entry_at config 100.0;
      append_entry_at config 200.0;
      let day_file = sole_audit_day_file config in
      (* Unsettled immediate same-length in-place overwrite must never be served stale. *)
      let unsettled_first =
        Audit_log.read_entries_matching ~n:10 ~keep:(fun _ -> true) config
      in
      check (list (float 0.001)) "initial unsettled read" [ 100.0; 200.0 ]
        (List.map (fun (e : Audit_log.audit_entry) -> e.timestamp) unsettled_first);
      let same_len_body = row_json 111.0 "keeper-a" ^ "\n" ^ row_json 222.0 "keeper-a" ^ "\n" in
      Out_channel.with_open_bin day_file (fun oc -> output_string oc same_len_body);
      let unsettled_after =
        Audit_log.read_entries_matching ~n:10 ~keep:(fun _ -> true) config
      in
      check (list (float 0.001)) "unsettled same-length overwrite is observed immediately"
        [ 111.0; 222.0 ]
        (List.map (fun (e : Audit_log.audit_entry) -> e.timestamp) unsettled_after);
      (* Settle the file so the stat-validated cache populates and serves warm hits. *)
      settle ();
      let first = Audit_log.read_entries_matching ~n:10 ~keep:(fun _ -> true) config in
      check (list (float 0.001)) "settled read" [ 111.0; 222.0 ]
        (List.map (fun (e : Audit_log.audit_entry) -> e.timestamp) first);
      let warm = Audit_log.read_entries_matching ~n:10 ~keep:(fun _ -> true) config in
      check (list (float 0.001)) "warm cached read" [ 111.0; 222.0 ]
        (List.map (fun (e : Audit_log.audit_entry) -> e.timestamp) warm);
      (* Settled external append with unterminated line, then completion + newline. *)
      Test_file_fixture.append_bytes day_file (row_json 300.0 "keeper-a");
      settle ();
      let with_unterminated =
        Audit_log.read_entries_matching ~n:10 ~keep:(fun _ -> true) config
      in
      check (list (float 0.001)) "unterminated trailing row is observed" [ 111.0; 222.0; 300.0 ]
        (List.map (fun (e : Audit_log.audit_entry) -> e.timestamp) with_unterminated);
      Test_file_fixture.append_bytes day_file ("\n" ^ row_json 400.0 "keeper-a" ^ "\n");
      settle ();
      let after_complete =
        Audit_log.read_entries_matching ~n:10 ~keep:(fun _ -> true) config
      in
      check (list (float 0.001)) "completed line + appended line are not duplicated"
        [ 111.0; 222.0; 300.0; 400.0 ]
        (List.map (fun (e : Audit_log.audit_entry) -> e.timestamp) after_complete);
      (* Same-inode O_TRUNC + larger rewrite must trigger full re-parse via sample check. *)
      let larger_rewrite =
        String.concat "\n"
          [ row_json 501.0 "keeper-b"
          ; row_json 502.0 "keeper-b"
          ; row_json 503.0 "keeper-b"
          ; row_json 504.0 "keeper-b"
          ; row_json 505.0 "keeper-b"
          ]
        ^ "\n"
      in
      Out_channel.with_open_bin day_file (fun oc -> output_string oc larger_rewrite);
      settle ();
      let after_larger_trunc =
        Audit_log.read_entries_matching ~n:10 ~keep:(fun _ -> true) config
      in
      check (list (float 0.001)) "same-inode O_TRUNC + larger rewrite does not splice stale prefix"
        [ 501.0; 502.0; 503.0; 504.0; 505.0 ]
        (List.map (fun (e : Audit_log.audit_entry) -> e.timestamp) after_larger_trunc);
      (* Atomic file replacement changes inode and invalidates cache. *)
      let replacement = day_file ^ ".replacement" in
      let replacement_body = row_json 900.0 "keeper-z" ^ "\n" in
      Out_channel.with_open_bin replacement (fun oc -> output_string oc replacement_body);
      Unix.rename replacement day_file;
      settle ();
      let after_replace =
        Audit_log.read_entries_matching ~n:10 ~keep:(fun _ -> true) config
      in
      check (list (float 0.001)) "replacement invalidates day cache" [ 900.0 ]
        (List.map (fun (e : Audit_log.audit_entry) -> e.timestamp) after_replace);
      (* Deletion invalidates cache cleanly. *)
      Sys.remove day_file;
      check (list (float 0.001)) "removed file returns empty" []
        (List.map (fun (e : Audit_log.audit_entry) -> e.timestamp)
           (Audit_log.read_entries_matching ~n:10 ~keep:(fun _ -> true) config)))
;;

let test_settled_tail_stamp_tracks_mutations_and_corrupt_rows () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      let settle () = Unix.sleepf 0.06 in
      (* Missing audit directory is not cacheable. *)
      check (option string) "missing audit dir returns None" None
        (Audit_log.settled_tail_stamp ~n:10 config);
      append_entry_at config 100.0;
      append_entry_at config 200.0;
      (* Unsettled freshly-written file returns None. *)
      check bool "unsettled file returns None" true
        (Option.is_none (Audit_log.settled_tail_stamp ~n:10 config));
      settle ();
      (* Before day_cache is populated by a read, returns None. *)
      check bool "uncached settled file returns None before first read" true
        (Option.is_none (Audit_log.settled_tail_stamp ~n:10 config));
      ignore (Audit_log.read_entries_matching ~n:10 ~keep:(fun _ -> true) config);
      let stamp1 = Audit_log.settled_tail_stamp ~n:10 config in
      check bool "settled cached store yields a stamp" true (Option.is_some stamp1);
      check (option string) "unchanged store yields identical stamp" stamp1
        (Audit_log.settled_tail_stamp ~n:10 config);
      (* Appending a new entry changes the stamp after settling. *)
      append_entry_at config 300.0;
      check bool "unsettled append returns None" true
        (Option.is_none (Audit_log.settled_tail_stamp ~n:10 config));
      settle ();
      ignore (Audit_log.read_entries_matching ~n:10 ~keep:(fun _ -> true) config);
      let stamp2 = Audit_log.settled_tail_stamp ~n:10 config in
      check bool "settled append yields a new stamp" true
        (Option.is_some stamp2 && stamp1 <> stamp2);
      (* Corrupt row suppresses settled_tail_stamp so error logging is never skipped. *)
      let day_file = sole_audit_day_file config in
      Fs_compat.append_lines day_file "{\"timestamp\":400.0}\n";
      settle ();
      ignore (Audit_log.read_entries_matching ~n:10 ~keep:(fun _ -> true) config);
      check bool "corrupt row forces None stamp" true
        (Option.is_none (Audit_log.settled_tail_stamp ~n:10 config)))
;;

let () =
  run "Audit_log"
    [
      ( "audit_log",
        [
          test_case "non-public details deduplicate canonical keys" `Quick
            test_non_public_details_deduplicate_canonical_keys;
          test_case "audit event severity filters before paging" `Quick
            test_audit_events_filter_severity_before_paging;
          test_case "day bounds match the written day file" `Quick
            test_day_bounds_match_the_written_day_file;
          test_case "read_entries is chronological and drops corrupt rows"
            `Quick test_read_entries_is_chronological_and_drops_corrupt_rows;
          test_case "read_entries survives interleaved undecodable rows" `Quick
            test_read_entries_survives_interleaved_undecodable_rows;
          test_case "read_entries window bounds rows read" `Quick
            test_read_entries_window_bounds_rows_read_not_entries_returned;
          test_case "cached day file tracks appends, replacements, and deletion" `Quick
            test_cached_day_file_tracks_appends_replacements_and_truncation;
          test_case "settled_tail_stamp tracks mutations and corrupt rows" `Quick
            test_settled_tail_stamp_tracks_mutations_and_corrupt_rows;
        ] );
      ( "codec_roundtrip",
        [
          test_case "simple actions round-trip" `Quick
            test_codec_roundtrip_simple_actions;
          test_case "parametric actions round-trip" `Quick
            test_codec_roundtrip_parametric_actions;
          test_case "unknown preserves wire" `Quick
            test_codec_unknown_preserves_wire;
          test_case "empty payload edge case" `Quick
            test_codec_empty_payload;
          test_case "runtime_config_write event projection" `Quick
            test_runtime_config_write_event_projection;
          test_case "runtime_config_write assignment projection" `Quick
            test_runtime_config_write_assignment_projection;
          test_case "runtime_config_write routing list projection" `Quick
            test_runtime_config_write_routing_list_projection;
          test_case "matching read counts matches not rows" `Quick
            test_matching_read_counts_matches_not_rows;
        ] );
    ]
