let stream_path = "/api/v1/tool-metrics/series/stream"

(* A read shows a tool by its public name, which the catalog decides. *)
let topics = [ `Tool_metrics; `Tools ]

let reader ~config request () =
  match Server_tool_series_read.tool_series_snapshot ~config ~request ~clock:Time_compat.now with
  | Error detail -> Server_change_stream.Refused detail
  | Ok snapshot ->
    Until_change { frame = snapshot.frame; next_change_at = Some snapshot.next_change_at }
;;

let add_routes ~sw ~clock router =
  Server_change_stream.add_route ~sw ~clock ~path:stream_path ~topics
    ~request:Server_tool_series_read.tool_series_request ~reader router
;;
