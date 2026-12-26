open Result.Syntax

(* A tab's network log: at most [requests_limit] requests, oldest first, with
   how many older ones were dropped. An address keeps at most
   [path_bytes_limit] bytes of its path, and a header list at most
   [header_names_limit] names, with their total. The same limits as the
   automation Firefox log the cleanup removed (feac9aa2). *)
let requests_limit = 200
let path_bytes_limit = 500
let header_names_limit = 64
let redacted_value = "REDACTED"
(* ego lite 0.6.2.9 keeps the newest 10,000 events of a Page and drops older
   ones without a word (L8 evidence). A read that drains that many may have
   lost the oldest. *)
let ego_buffer_events = 10_000

let rules = `Assoc ["requests",`Int requests_limit;"pathBytes",`Int path_bytes_limit;
  "headerNames",`Int header_names_limit;"egoBuffer",`Int ego_buffer_events;"redacted",`String redacted_value]

(* ego's Page sessions already have the Network domain on, so page.events()
   holds Network events with no Network.enable (L8 evidence). That buffer is
   one per Page in the SDK process and every drain empties it: the workflow
   events step, native typing and the network read all drain it, so each
   goes through mascPageEvents or mascNetworkLog here. A drain moves the
   Network events into the Page's log, as rows that keep no header value,
   cookie, body or query value, and keeps the rest for the next
   mascPageEvents, so a network read takes no event from the others. *)
let drain_source = Browser_script_source.ego_page_events

let script = String.concat "\n" ["const mascNetworkRules = " ^ Yojson.Safe.to_string rules ^ ";"; drain_source]

type names = { listed : string list; total : int }
type outcome =
  | Pending
  | Responded of { status : int; mime_type : string; response_headers : names }
  | Completed of { status : int; mime_type : string; bytes_received : int; response_headers : names }
  | Failed of string
type request = { method_ : string; url : string; url_cut : bool; timestamp : int; request_headers : names; outcome : outcome }
type log = { requests : request list; dropped : int; malformed : int; last_malformed : string option; full_buffer_reads : int }

let shape what = Error ("ego answered " ^ what ^ " in another shape")

let names_of = function
  | `Assoc ["names",`List items;"total",`Int total] | `Assoc ["total",`Int total;"names",`List items]
    when total >= 0 && List.length items = min total header_names_limit ->
    let listed = List.filter_map (function `String name -> Some name | _ -> None) items in
    if List.length listed = List.length items then Ok {listed; total} else shape "a header name list"
  | _ -> shape "a header name list"

let is_scheme_char c = match c with 'a'..'z' | '0'..'9' | '+' | '-' | '.' -> true | _ -> false

(* The address must already be what the script makes of it: only a scheme,
   or a host with no user, no fragment and every query value replaced. An
   address that is not is refused, not repaired. *)
let redacted_url ~cut text =
  let length = String.length text in
  if length >= 2 && text.[length - 1] = ':' && (match text.[0] with 'a'..'z' -> true | _ -> false)
     && String.for_all is_scheme_char (String.sub text 0 (length - 1)) then
    (if cut then Ok text else shape "a scheme-only address that is not marked cut")
  else if String.exists (fun c -> c = '\n' || c = '\r') text then
    shape "an address that contains a line break"
  else
    match Url_text.read text with
    | None -> shape "an address that cannot be read"
    | Some uri ->
    match Uri.scheme uri, Uri.host uri, Uri.userinfo uri, Uri.fragment uri with
    | Some _, Some host, None, None
      when host <> "" && List.for_all (fun (_, values) -> List.for_all (String.equal redacted_value) values) (Uri.query uri) ->
      Ok text
    | _ -> shape "an address that keeps a user, a fragment or a query value"

let request_of = function
  | `Assoc fields ->
    let field name = List.assoc_opt name fields in
    let common = ["method";"url";"urlCut";"timestamp";"requestHeaders";"state"] in
    (match field "method", field "url", field "urlCut", field "timestamp", field "requestHeaders", field "state" with
     | Some (`String method_), Some (`String url), Some (`Bool url_cut), Some (`Int timestamp), Some headers, Some (`String state)
       when timestamp >= 0 ->
       let* url = redacted_url ~cut:url_cut url in
       let* request_headers = names_of headers in
       let* outcome = match state with
         | "pending" when String_assoc.keys_are common fields -> Ok Pending
         | "responded" when String_assoc.keys_are (common @ ["status";"mimeType";"responseHeaders"]) fields ->
           (match field "status", field "mimeType", field "responseHeaders" with
            | Some (`Int status), Some (`String mime_type), Some headers ->
              let* response_headers = names_of headers in
              Ok (Responded {status; mime_type; response_headers})
            | _ -> shape "a responded request")
         | "completed" when String_assoc.keys_are (common @ ["status";"mimeType";"bytesReceived";"responseHeaders"]) fields ->
           (match field "status", field "mimeType", field "bytesReceived", field "responseHeaders" with
            | Some (`Int status), Some (`String mime_type), Some (`Int bytes_received), Some headers when bytes_received >= 0 ->
              let* response_headers = names_of headers in
              Ok (Completed {status; mime_type; bytes_received; response_headers})
            | _ -> shape "a completed request")
         | "failed" when String_assoc.keys_are (common @ ["error"]) fields ->
           (match field "error" with Some (`String reason) -> Ok (Failed reason) | _ -> shape "a failed request")
         | _ -> shape "a request state" in
       Ok {method_; url; url_cut; timestamp; request_headers; outcome}
     | _ -> shape "a request")
  | _ -> shape "a request"

let of_json = function
  | `Assoc fields when String_assoc.keys_are ["requests";"dropped";"malformedEvents";"fullBufferReads"] fields ->
    (match List.assoc "requests" fields, List.assoc "dropped" fields, List.assoc "malformedEvents" fields,
           List.assoc "fullBufferReads" fields with
     | `List rows, `Int dropped, `Assoc malformed, `Int full_buffer_reads
       when List.length rows <= requests_limit && dropped >= 0 && full_buffer_reads >= 0
            && String_assoc.keys_are ["count";"last"] malformed ->
       let* malformed, last_malformed = match List.assoc "count" malformed, List.assoc "last" malformed with
         | `Int count, `Null when count = 0 -> Ok (count, None)
         | `Int count, `String reason when count > 0 -> Ok (count, Some reason)
         | _ -> shape "the malformed event count" in
       let* requests = List.fold_right (fun row collected ->
           let* collected = collected in
           let* request = request_of row in
           Ok (request :: collected)) rows (Ok []) in
       Ok {requests; dropped; malformed; last_malformed; full_buffer_reads}
     | _ -> shape "a network log")
  | _ -> shape "a network log"

let names_json {listed; total} = `Assoc ["names",`List (List.map (fun name -> `String name) listed);"total",`Int total]
let request_json {method_; url; url_cut; timestamp; request_headers; outcome} =
  let base = ["method",`String method_;"url",`String url;"urlCut",`Bool url_cut;"timestamp",`Int timestamp;
              "requestHeaders",names_json request_headers] in
  `Assoc (base @ match outcome with
    | Pending -> ["state",`String "pending"]
    | Responded {status; mime_type; response_headers} ->
      ["state",`String "responded";"status",`Int status;"mimeType",`String mime_type;
       "responseHeaders",names_json response_headers]
    | Completed {status; mime_type; bytes_received; response_headers} ->
      ["state",`String "completed";"status",`Int status;"mimeType",`String mime_type;
       "bytesReceived",`Int bytes_received;"responseHeaders",names_json response_headers]
    | Failed reason -> ["state",`String "failed";"error",`String reason])

(* Rebuilt from what was parsed, so a field the script did not name never
   reaches the caller. *)
let to_json ~tab {requests; dropped; malformed; last_malformed; full_buffer_reads} =
  `Assoc ["tabId",`Int tab;"requests",`List (List.map request_json requests);"dropped",`Int dropped;
          "malformedEvents",`Assoc ["count",`Int malformed;"last",(match last_malformed with Some reason -> `String reason | None -> `Null)];
          "fullBufferReads",`Int full_buffer_reads]

let receipt ~tab value = Result.map (to_json ~tab) (of_json value)
