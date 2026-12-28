let count key output = match output with
  | `Assoc fields -> (match List.assoc_opt key fields with Some (`List values) -> List.length values | Some _ | None -> 0)
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> 0

let observation output =
  Lane_worker_reply.text ~structured:output ~is_error:false (Printf.sprintf "%d rows" (count "rows" output))

let status output = match output with
  | `Assoc fields -> (match List.assoc_opt "status" fields with Some (`String status) -> status | Some _ | None -> "")
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> ""

let action output =
  Lane_worker_reply.text ~structured:output ~is_error:false (status output)

let with_count count requests =
  Lane_worker_reply.text ~structured:(`Assoc [ "requests", `List requests ]) ~is_error:false
    ("Pending (" ^ count ^ ")")

let listing requests = with_count (string_of_int (List.length requests)) requests
let bytes result = Lane_worker_reply.bytes result

(* Measure the actual empty envelope once. Decimal digits in the summary
   need no JSON escaping. Inside the array add each encoded request and
   one comma between neighbours. *)
let empty = with_count "" []
(* The compact summary leaves room for a full integer id even when a
   request was recorded at the old worker's exact byte limit. *)
let reserved = bytes empty
let required overhead count items = overhead + String.length (string_of_int count) + items

let single overhead request =
  required overhead 1 (String.length (Yojson.Safe.to_string request))

let listing_bytes request = single reserved request

let pack ~overhead ~max_reply_bytes requests =
  let buffer = Buffer.create 256 in
  let max_item_bytes = max_reply_bytes - required reserved 1 0 in
  let rec loop kept count size = function
    | [] -> List.rev kept
    | item :: rest ->
        Buffer.clear buffer;
        Yojson.Safe.to_buffer buffer item;
        let item_bytes = Buffer.length buffer in
        let next = size + item_bytes + (if count = 0 then 0 else 1) in
        if item_bytes <= max_item_bytes && required overhead (count + 1) next <= max_reply_bytes then
          loop (item :: kept) (count + 1) next rest
        else loop kept count size rest
  in
  loop [] 0 0 requests

let overhead_for = function
  | Some id -> Lane_worker_reply.bytes ~id empty
  | None -> reserved

let select ?id ~max_reply_bytes = function
  | [] -> []
  | [request] as one ->
      (* The reservation already covers every integer id. *)
      let overhead = match id with
        | None | Some (Mcp_protocol.Jsonrpc.Int _ | Null) -> reserved
        | Some (String _) -> max reserved (overhead_for id) in
      if single overhead request <= max_reply_bytes then one else []
  | requests -> pack ~overhead:(overhead_for id) ~max_reply_bytes requests
