module S = Mcp_protocol.Mcp_types

let text_result ?structured ~is_error text : S.tool_result =
  { content = [ S.TextContent { type_ = "text"; text; annotations = None } ];
    is_error = Some is_error; structured_content = structured; _meta = None }

let with_count count requests =
  text_result ~structured:(`Assoc [ "requests", `List requests ]) ~is_error:false
    (count ^ " host requests")

let listing requests = with_count (string_of_int (List.length requests)) requests
let bytes = Lane_worker_reply.bytes

(* Measure the actual empty envelope once. Decimal digits in the summary
   need no JSON escaping. Inside the array add each encoded request and
   one comma between neighbours. *)
let overhead = bytes (with_count "" [])
let required count items = overhead + String.length (string_of_int count) + items

let listing_bytes request = required 1 (String.length (Yojson.Safe.to_string request))

let pack ~max_reply_bytes requests =
  let buffer = Buffer.create 256 in
  let rec loop kept count size = function
    | [] -> List.rev kept
    | item :: rest ->
        Buffer.clear buffer;
        Yojson.Safe.to_buffer buffer item;
        let next = size + Buffer.length buffer + (if count = 0 then 0 else 1) in
        if required (count + 1) next <= max_reply_bytes then
          loop (item :: kept) (count + 1) next rest
        else loop kept count size rest
  in
  loop [] 0 0 requests

let select ~max_reply_bytes = function
  | [] -> []
  | [request] as one -> if listing_bytes request <= max_reply_bytes then one else []
  | requests -> pack ~max_reply_bytes requests
