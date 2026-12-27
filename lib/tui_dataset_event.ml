let event_type = "tui_v2_dataset_changed"

let announce ~dataset ?(fields = []) () =
  Sse_announcement.send ~event:(event_type ^ ":" ^ dataset) (fun () ->
    Sse.broadcast_to ~about:Sse_about.Workspace Sse.Observers
      (`Assoc
        ([ "type", `String event_type; "dataset", `String dataset ]
         @ fields
         @ [ "ts_unix", `Float (Time_compat.now ()) ])))
;;
