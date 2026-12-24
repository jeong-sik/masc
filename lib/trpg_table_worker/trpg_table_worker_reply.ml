module S = Mcp_protocol.Mcp_types

type t = S.tool_result

let result ?structured ?meta ~is_error text : t =
  { content = [ S.TextContent { type_ = "text"; text; annotations = None } ];
    is_error = Some is_error; structured_content = structured; _meta = meta }

let ok structured text = result ~structured ~is_error:false text
let error text = result ~is_error:true text

let observation rows =
  ok (`Assoc [ "rows", `List rows; "coverage", `List [] ]) (Printf.sprintf "%d rows" (List.length rows))

let acted answer =
  let status = match answer with
    | `Assoc fields -> (match List.assoc_opt "status" fields with Some (`String status) -> status | Some _ | None -> "")
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> "" in
  ok answer status

let listing requests =
  ok (`Assoc [ "requests", `List requests ]) (Printf.sprintf "%d host requests" (List.length requests))

let delivered accepted = ok (`Assoc [ "accepted", `Bool accepted ]) "consumed"
let effects declared = ok declared "declared"
let told view = ok view (Yojson.Safe.to_string view)

type refused = Said_no of string | Not_read of string

let refused transfer why =
  let disposition = match Lane_action_laws.worker_status transfer false with
    | Lane_action_laws.Package_failed_before_effect -> Tool_result.Proven_pre_effect
    | Lane_action_laws.Package_confirmed | Lane_action_laws.Package_outcome_unknown ->
      Tool_result.Effect_outcome_unknown in
  let code, class_, message = match why with
    | Said_no message -> "refused", Tool_result.Workflow_rejection, message
    | Not_read message -> "unavailable", Tool_result.Runtime_failure, message in
  result ~is_error:true message ~structured:(`Assoc [ "code", `String code; "message", `String message ])
    ~meta:(Lane_addon_tool_result.of_failure class_ disposition)
