module Identity = Keeper_identity_tools

type ending =
  | Opening_timeout
  | Access_changed
  | Viewer_closed
  | Setup_failed of Identity.catalog_watch_error
  | Remote of Mcp_client_listen.ending

let run ~clock ~heartbeat_s ~opening_timeout_s ~authorized ~heartbeat ~prepare
    ~transport ~max_frame_bytes ~resources ~on_event =
  let current = ref authorized and acknowledged = ref false in
  let watch () =
    if not (authorized ()) then Access_changed else
    match prepare () with
    | Error reason -> Setup_failed reason
    | Ok (feed : Identity.catalog_watch) ->
      current := feed.current;
      let emit event =
        (match event with
         | Mcp_client_listen.Acknowledged _ -> acknowledged := true
         | Tools_changed | Resources_changed | Prompts_changed | Resource_updated _ -> ());
        on_event event in
      (* A server can cancel without a final result. Give a split completion
         one heartbeat to arrive, without timing out a quiet live stream. *)
      let closing, notified = Eio.Promise.create () in
      let await_completion () =
        Eio.Promise.await closing;
        Eio.Time.sleep clock heartbeat_s;
        Mcp_client_listen.Cancelled in
      let listen () =
        feed.listen ~transport ~max_frame_bytes ~resources ~on_event:emit
          ~on_closing:(fun () -> Eio.Promise.resolve notified ()) in
      let ending = Eio.Fiber.first listen await_completion in
      if not (feed.current ()) then Access_changed else
      match ending with
      | Mcp_client_listen.Stopped -> Viewer_closed
      | (Unsupported | Refused _ | Invalid_stream | Frame_too_large | Disconnected
        | Cancelled | Completed) as reason -> Remote reason
  in
  let rec keep_alive () =
    Eio.Time.sleep clock heartbeat_s;
    if not (!current ()) then Access_changed
    else if not (heartbeat ()) then Viewer_closed
    else keep_alive () in
  let opening () =
    Eio.Time.sleep clock opening_timeout_s;
    if !acknowledged then Eio.Fiber.await_cancel () else Opening_timeout in
  Eio.Fiber.first watch (fun () -> Eio.Fiber.first opening keep_alive)
