let row_changed_event = "keeper_row_changed"
let roster_changed_event = "keeper_roster_changed"

let announce ~event ?keeper_name ~about fields =
  Sse_announcement.send_from_writer ~event ?keeper_name (fun () ->
    Sse.broadcast_to ~about Sse.Observers
      (`Assoc (("type", `String event) :: fields @ [ "ts_unix", `Float (Time_compat.now ()) ])))
;;

let changed ~keeper_name =
  Option.iter
    (fun about ->
      announce ~event:row_changed_event ~keeper_name ~about [ "name", `String keeper_name ])
    (Keeper_event_topic.of_keeper_name keeper_name)
;;

(* The roster names no Keeper. *)
let roster_changed () = announce ~event:roster_changed_event ~about:Sse_about.Workspace []
