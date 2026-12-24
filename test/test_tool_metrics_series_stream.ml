module Api = Server_tool_series_read
module Stream = Server_tool_metrics_series_stream

let event topic =
  let payload = { Sse_event.Types.topic; scope = `Workspace } in
  let fields = Sse_event.dashboard_observation_changed_payload_to_json payload
    |> Yojson.Safe.Util.to_assoc in
  { Masc.Sse.ext_frame = ""
  ; ext_payload = `Assoc
      (["type", `String Masc.Workspace_dataset_event.event_type;
        "dataset", `String (Masc.Workspace_dataset_event.dataset_name
          (Masc.Workspace_dataset_event.Dashboard_observation payload))] @ fields)
  ; ext_event_id = 1
  ; ext_about = Masc.Sse.About.Workspace }

let test_invalidation_uses_typed_topic () =
  Alcotest.(check bool) "metric writer accepted" true (Stream.is_invalidation (event `Tool_metrics));
  Alcotest.(check bool) "catalog-derived public names accepted" true (Stream.is_invalidation (event `Tools));
  Alcotest.(check bool) "an unrelated topic does not scan series" false (Stream.is_invalidation (event `Logs));
  let malformed = { (event `Tool_metrics) with ext_payload =
    `Assoc ["type", `String Masc.Workspace_dataset_event.event_type;
      "dataset", `String "dashboard_observation"; "topic", `String "tool_metrics";
      "scope", `String "unknown"] } in
  Alcotest.(check bool) "unknown authority scope refused" false (Stream.is_invalidation malformed)

let test_source_notification_wakes_until_withdrawn () =
  let base_path = Filename.temp_dir "tool-series-source-" "" in
  let id = "test-tool-series-source" in
  Fun.protect ~finally:(fun () ->
    Masc.Sse.unsubscribe_external id;
    Fs_compat.remove_tree base_path) (fun () ->
    let seen = ref 0 in
    Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id
      ~callback:(fun notification -> if Stream.is_invalidation notification then incr seen) ();
    Masc.Workspace_dataset_event.announce_dashboard_observation
      ~scope:`Workspace `Tool_metrics;
    Alcotest.(check int) "committed observation wakes query" 1 !seen;
    Masc.Sse.unsubscribe_external id;
    Masc.Workspace_dataset_event.announce_dashboard_observation
      ~scope:`Workspace `Tool_metrics;
    Alcotest.(check int) "withdrawn query stays retired" 1 !seen)

let test_native_snapshots_expire_rows_without_writes () =
  let base_path = Filename.temp_dir "tool-series-stream-" "" in
  Fun.protect ~finally:(fun () ->
    Tool_metrics_store.reset_for_testing ();
    Fs_compat.remove_tree base_path) (fun () ->
    let config = Masc.Workspace.default_config base_path in
    let now = 1_793_750_400.0 +. 1800.0 in
    let ts = now -. 3600.0 +. 10.0 in
    let request : Server_tool_series_read.tool_series_request =
      { since_hours = 1.0; width = Tool_metrics_series.Hour;
        utc_offset_min = 0; tool_name = Some "read" } in
    let get_ok = function Ok value -> value | Error error -> Alcotest.fail error in
    let observe now = Api.tool_series_snapshot ~config ~request ~clock:(fun () -> now) |> get_ok in
    let total snapshot =
      let data = match String.split_on_char '\n' snapshot.Api.frame with
        | [line; ""; ""] when String.starts_with ~prefix:"data: " line ->
            String.sub line 6 (String.length line - 6)
        | _ -> Alcotest.failf "not one data line: %S" snapshot.Api.frame in
      Yojson.Safe.Util.(Yojson.Safe.from_string data |> member "total"
        |> member "call_count" |> to_int) in
    Alcotest.(check int) "first REST read" 0 (total (observe now));
    Tool_metrics_store.insert ~masc_root:(Masc.Workspace.masc_dir config)
      ~result_bytes:0
      ~failure_class:None
      { record_id = "expires"; ts; tool_name = "read"; disposition = "completed";
        duration_ms = 2.0 } |> get_ok;
    let before = observe now in
    Alcotest.(check int) "a commit is visible without a notice" 1 (total before);
    let at_cutoff = observe (Float.pred before.next_change_at) in
    Alcotest.(check int) "included at exact lower cutoff" 1 (total at_cutoff);
    let after = observe before.next_change_at in
    Alcotest.(check int) "native frame expires row without new writes" 0 (total after);
    Alcotest.(check int) "snapshot reads retain no background query registration" 0
      (Masc.Sse.external_subscriber_count_with_prefix "tool-series:"))

let eio_test name test = Alcotest.test_case name `Quick (fun () ->
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Fun.protect ~finally:Fs_compat.clear_fs test))

let () = Alcotest.run "Tool metrics series stream"
  ["contract", [Alcotest.test_case "typed invalidation selection" `Quick test_invalidation_uses_typed_topic;
     eio_test "source notification and subscription retirement" test_source_notification_wakes_until_withdrawn;
     eio_test "native snapshot obeys actual row expiry" test_native_snapshots_expire_rows_without_writes]]
