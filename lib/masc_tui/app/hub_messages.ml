open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store

let stream_spec_of_id = function
  | Subscriptions.Stream_observer -> Sse_hub.Stream_spec.default_observer
  | Subscriptions.Stream_fleet -> Sse_hub.Stream_spec.default_fleet
  | Subscriptions.Stream_model_metrics -> Sse_hub.Stream_spec.model_metrics
  | Subscriptions.Stream_tool_metrics_series ->
      Sse_hub.Stream_spec.tool_metrics_series
  | Subscriptions.Stream_logs { since_seq } ->
      Sse_hub.Stream_spec.logs ?since_seq ()
  | Subscriptions.Stream_machine subscription -> Sse_hub.Stream_spec.machine subscription

let stream_id_of_kind = function
  | Sse_hub.Stream_spec.Observer -> Subscriptions.Stream_observer
  | Sse_hub.Stream_spec.Fleet -> Subscriptions.Stream_fleet
  | Sse_hub.Stream_spec.Model_metrics -> Subscriptions.Stream_model_metrics
  | Sse_hub.Stream_spec.Tool_metrics_series ->
      Subscriptions.Stream_tool_metrics_series
  | Sse_hub.Stream_spec.Logs { since_seq } ->
      Subscriptions.Stream_logs { since_seq }
  | Sse_hub.Stream_spec.Machine subscription -> Subscriptions.Stream_machine subscription

type hub_delivery = Hub_snapshot of Executor_bus.bus_key | Hub_event | Hub_receipt

(* A view-stream frame that cannot be applied is reported like an
   undecodable observer frame, so the failure is on the incident list instead
   of vanishing. *)
let skipped_stream_frame ~epoch detail =
  [
    ( Hub_event
    , Msg.Sse_event
        {
          epoch;
          event =
            Msg.Sse_observer_delivery
              { cursor = None; decoded = Wire_observer.Undecodable detail };
        } );
  ]

let machine_publication_message ~epoch subscription publication =
  ( Hub_snapshot (Executor_bus.Key_machine (epoch, subscription))
  , Msg.Sse_event
      { epoch; event = Msg.Sse_machine_publication (subscription, publication) } )

let decode_hub_event_msgs ~epoch ~observed_at ev =
  match ev with
  | Sse_hub.Freshness { stream; freshness } ->
      let sid = stream_id_of_kind stream in
      let delivery =
        match (stream, freshness) with
        (* A reading is as old as the connection that told it, so the screen
           takes both in the order they came. *)
        | Sse_hub.Stream_spec.Fleet, _ | _, Health.Workspace_mismatch _ -> Hub_receipt
        | ( ( Sse_hub.Stream_spec.Observer | Sse_hub.Stream_spec.Model_metrics
            | Sse_hub.Stream_spec.Tool_metrics_series | Sse_hub.Stream_spec.Logs _
            | Sse_hub.Stream_spec.Machine _ )
          , ( Health.Connecting | Health.Live _ | Health.Reconnecting _
            | Health.Stale _ | Health.Disconnected _ ) ) ->
            Hub_snapshot (Executor_bus.Key_freshness (epoch, sid))
      in
      let receipt = (delivery, Msg.Sse_freshness { epoch; stream = sid; freshness }) in
      (match stream with
      | Sse_hub.Stream_spec.Machine subscription
        when Wire_machine_stream.is_access_refusal freshness ->
          (* A refusal replaces even a frame already queued for the view. A
             separate freshness slot may be drained before that stale raster. *)
          [ receipt;
            machine_publication_message ~epoch subscription Wire_machine_stream.Unavailable ]
      | Sse_hub.Stream_spec.Observer
      | Sse_hub.Stream_spec.Fleet
      | Sse_hub.Stream_spec.Model_metrics | Sse_hub.Stream_spec.Tool_metrics_series
      | Sse_hub.Stream_spec.Logs _ | Sse_hub.Stream_spec.Machine _ ->
          [ receipt ])
  | Sse_hub.Observer_handshake hs ->
      [ (Hub_receipt, Msg.Sse_event { epoch; event = Msg.Sse_observer_handshake hs }) ]
  | Sse_hub.Observer_delivery delivery ->
      [ (Hub_event, Msg.Sse_event { epoch; event = Msg.Sse_observer_delivery delivery }) ]
  | Sse_hub.Fleet_event fleet_ev ->
      [ (Hub_receipt, Msg.Sse_event { epoch; event = Msg.Sse_fleet fleet_ev }) ]
  | Sse_hub.Raw_frame { stream; name; frame } -> (
      match stream with
      | Sse_hub.Stream_spec.Logs _ -> (
          match Yojson.Safe.from_string frame.data with
          | exception Yojson.Json_error msg ->
              skipped_stream_frame ~epoch ("log stream: invalid JSON frame: " ^ msg)
          | json -> (
              match Wire_infra.decode_system_log_frame json with
              | Ok log_frame ->
                  [ (Hub_event, Msg.Sse_event { epoch; event = Msg.Sse_log_frame log_frame }) ]
              | Error reason -> skipped_stream_frame ~epoch ("log stream: " ^ reason)))
      | Sse_hub.Stream_spec.Model_metrics -> (
          (* The stream is opened with the chart's window and bucket
             (Wire_model_metrics.models_metrics_stream_path), so every snapshot
             frame replaces the chart. *)
          let skipped = skipped_stream_frame ~epoch in
          match Yojson.Safe.from_string frame.data with
          | exception Yojson.Json_error msg ->
              skipped ("model metrics stream: invalid JSON frame: " ^ msg)
          | json ->
              if Wire_common.has_field json "window_minutes" then (
                match Wire_model_metrics.decode_models_metrics ~observed_at json with
                | Ok snap
                  when snap.window_minutes
                       = Wire_model_metrics.models_chart_window_minutes
                       && snap.bucket_minutes
                          = Wire_model_metrics.models_chart_bucket_minutes ->
                    [
                      ( Hub_event
                      , Msg.Sse_event
                          {
                            epoch;
                            event = Msg.Sse_models_metrics_snapshot snap;
                          } );
                    ]
                | Ok snap ->
                    skipped
                      (Printf.sprintf
                         "model metrics stream answered window=%d \
                          bucket_min=%d; the chart asked window=%d \
                          bucket_min=%d"
                         snap.window_minutes snap.bucket_minutes
                         Wire_model_metrics.models_chart_window_minutes
                         Wire_model_metrics.models_chart_bucket_minutes)
                | Error reason -> skipped ("model metrics stream: " ^ reason))
              else if Wire_common.has_field json "error" then
                skipped
                  (match Wire_common.optional_nonblank_string json "error" with
                  | Ok (Some msg) -> "model metrics stream: " ^ msg
                  | Ok None | Error _ -> "model metrics stream error")
              else skipped "model metrics stream: frame has neither window_minutes nor error")
      | Sse_hub.Stream_spec.Tool_metrics_series -> (
          match Yojson.Safe.from_string frame.data with
          | exception Yojson.Json_error msg ->
              skipped_stream_frame ~epoch
                ("tool series stream: invalid JSON frame: " ^ msg)
          | json -> (
              match Wire_tool_series.decode_stream json with
              | Ok summary ->
                  [
                    ( Hub_event
                    , Msg.Sse_event { epoch; event = Msg.Sse_tool_series summary } );
                  ]
              | Error reason ->
                  (* A failed read arrives as {"error": detail}, and the server
                     then ends the stream (Server_tool_metrics_series_stream). *)
                  skipped_stream_frame ~epoch
                    (match Wire_common.optional_nonblank_string json "error" with
                    | Ok (Some detail) -> "tool series stream: " ^ detail
                    | Ok None | Error _ -> "tool series stream: " ^ reason)))
      | Sse_hub.Stream_spec.Machine subscription ->
          (match Wire_machine_stream.decode_event ~source:subscription.source ~name ~data:frame.data with
          | Ok None -> []
          | Ok (Some publication) ->
              [ machine_publication_message ~epoch subscription publication ]
          | Error reason ->
              machine_publication_message ~epoch subscription Wire_machine_stream.Unavailable
              :: skipped_stream_frame ~epoch ("machine stream: " ^ reason))
      | Sse_hub.Stream_spec.Observer
      | Sse_hub.Stream_spec.Fleet -> [])

let publish_hub_messages bus =
  List.iter (function
    | Hub_snapshot key, msg -> Ui_bus.publish_snapshot bus ~key msg
    | Hub_event, msg -> Ui_bus.publish_stream bus msg
    | Hub_receipt, msg -> Ui_bus.publish_stream_receipt bus msg)

let publish_hub_event ~worker ~bus ~epoch ev =
  let observed_at = Clock.Mono.now () in
  let msgs =
    match ev with
    | Sse_hub.Raw_frame { frame; _ }
      when String.length frame.data > Executor_http.worker_decode_threshold_bytes ->
        Worker_pool.submit_cpu worker ~name:"tui_sse_frame_decode" (fun () ->
            decode_hub_event_msgs ~epoch ~observed_at ev)
    | Sse_hub.Freshness _
    | Sse_hub.Observer_handshake _
    | Sse_hub.Observer_delivery _
    | Sse_hub.Fleet_event _
    | Sse_hub.Raw_frame _ ->
        decode_hub_event_msgs ~epoch ~observed_at ev
  in
  publish_hub_messages bus msgs
