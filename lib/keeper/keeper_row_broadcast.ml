let row_changed_event = "keeper_row_changed"
let roster_changed_event = "keeper_roster_changed"

type target =
  | One_row of string
  | Every_row

let announce target =
  let event, fields, keeper_label, about =
    match target with
    | One_row keeper_name ->
      ( row_changed_event
      , [ "name", `String keeper_name ]
      , [ "keeper", keeper_name ]
      , Keeper_event_topic.of_keeper_name keeper_name )
    (* The roster names no Keeper. *)
    | Every_row -> roster_changed_event, [], [], Some Sse_about.Workspace
  in
  let report exn =
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string SseBroadcastFailures)
      ~labels:(keeper_label @ [ "site", event ])
      ();
    Log.Keeper.warn
      "keeper_row_broadcast: %s %s failed: %s"
      event
      (Yojson.Safe.to_string (`Assoc fields))
      (Printexc.to_string exn)
  in
  (* Every caller has already committed its write, and the registry calls this
     inside its lifecycle key lock before its own bookkeeping. A cancellation
     raised here would skip that bookkeeping, so it is reported like any
     failure; the caller's next suspension point still sees it. *)
  match
    Option.iter
      (fun about ->
        Sse.broadcast_to ~about Sse.Observers
          (`Assoc
            (("type", `String event) :: fields
             @ [ "ts_unix", `Float (Time_compat.now ()) ])))
      about
  with
  | () -> ()
  | exception exn -> report exn
;;

let changed ~keeper_name = announce (One_row keeper_name)
let roster_changed () = announce Every_row
