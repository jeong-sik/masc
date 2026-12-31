module S = Mcp_protocol.Mcp_types

type t = S.tool_result

let ok structured text = Lane_worker_reply.text ~structured ~is_error:false text
let error text = Lane_worker_reply.text ~is_error:true text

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
