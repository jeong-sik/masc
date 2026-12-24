module S = Mcp_protocol.Mcp_types
module Laws = Kept_request_laws

type t = S.tool_result

let result ?structured ~is_error text : t =
  { content = [ S.TextContent { type_ = "text"; text; annotations = None } ];
    is_error = Some is_error; structured_content = structured; _meta = None }

let refused why = result ~is_error:true why
let answered text structured = result ~structured ~is_error:false text
let observation output = answered "appraisal requests" output

let state id called judgment =
  answered called (`Assoc ([ "request_id", `String id; "state", `String called ] @ judgment))

let finished id judgment = state id "finished" [ "result", judgment ]

let status id (held : Candle_appraiser_worker_store.held option) = match held with
  | None -> state id "absent" []
  | Some (Laws.Waiting _) -> state id "pending" []
  | Some (Laws.Judged (_, judgment)) -> finished id judgment

let listing requests = answered "waiting requests" (`Assoc [ "requests", `List requests ])
let accepted = answered "kept" (`Assoc [ "accepted", `Bool true ])
