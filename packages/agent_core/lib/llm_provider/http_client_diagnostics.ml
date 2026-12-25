(* Diagnostics for requests that a provider edge rejects without a cause.
   A 4xx answer with no readable cause leaves the request as the only
   evidence, so [profile_opaque_client_error] logs the request's header sizes
   and body shape. Header values and message text are never logged. *)

(* Empirically measured (2026-05-31) against RunPod's *.proxy.runpod.net edge:
   a single request header LINE >= 8192 bytes is rejected by the cloudflare edge
   with an opaque "400 Bad Request" (server: cloudflare, empty body, cf-ray)
   BEFORE the request reaches the origin. The binding limit is per-header-line,
   NOT the header total — 20 x 500B headers (10 KB total) passed, while one
   8192B header did not. Body size (up to 2 MB) and malformed header values did
   not reproduce it. *)
let cdn_per_header_limit_bytes = 8192

(* key + ": " + value + CRLF — the on-wire size of one header line. *)
let header_line_bytes (key, value) = String.length key + String.length value + 4

(* Request header size profile (name + on-wire bytes, largest first). VALUES ARE
   OMITTED: header values may carry credentials (Authorization, tokens), so only
   sizes are logged. *)
let header_size_profile headers =
  headers
  |> List.map (fun ((k, _) as h) -> k, header_line_bytes h)
  |> List.sort (fun (_, a) (_, b) -> compare b a)
  |> List.map (fun (k, n) -> `Assoc [ "name", `String k; "bytes", `Int n ])
;;

let max_single_header_bytes headers =
  List.fold_left (fun acc h -> max acc (header_line_bytes h)) 0 headers
;;

(* On a 4xx, the response body from a provider edge is frequently an opaque
   "Bad Request" with no field-level cause (observed 2026-07-18 against
   ollama.com/v1 deepseek-v4-flash: ~78% of turns rejected, empty-detail body).
   The request that provoked it is then lost, because [HttpError] only carries
   the RESPONSE body. This logs a STRUCTURAL profile of the REQUEST body so a
   recurring provider 4xx can be attributed to a request shape without a repro
   harness or a full-body dump.

   Only structural facts are emitted — field presence, counts, message role
   sequence, and enumerable option values (response_format type, reasoning
   effort). Prompt/message TEXT and tool argument values are never logged: they
   may carry user content and do not distinguish an accepted shape from a
   rejected one. A body that is not JSON is reported as such rather than
   parsed. *)
(* Exhaustive over the closed [Yojson.Safe.t] variant — no catch-all, so a
   future Yojson constructor forces a compile update rather than silently
   mislabelling. The label helpers take a [Yojson.Safe.t option] so an ABSENT
   top-level field is distinguished from a present field whose value is [`Null]
   or the wrong type: a missing field and a malformed field are separate
   diagnostic facts, and reporting one as the other makes the profile lie. *)
let string_field_label : Yojson.Safe.t option -> Yojson.Safe.t = function
  | None -> `String "<absent>"
  | Some (`String s) -> `String s
  | Some `Null -> `String "<null>"
  | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    `String "<non-string>"
;;

(* Tri-state length of an optional top-level list field. An empty list and an
   absent field are separate facts (a body with no [messages] key differs from
   one with [messages: []]); a present non-list value is a third. *)
let list_len_field_label : Yojson.Safe.t option -> Yojson.Safe.t = function
  | None -> `String "<absent>"
  | Some (`List xs) -> `Int (List.length xs)
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) ->
    `String "<non-list>"
;;

(* Some providers wrap every function declaration in a single top-level [tools]
   element (Gemini nests them under [functionDeclarations]), so [tool_count] is
   1 regardless of how many declarations it holds. Reveal the nested count
   generically: if the first [tools] element is an object with a list-valued
   field, report that list's length. No provider key is named — any object with
   an inner list qualifies; anything else is [<n/a>]. *)
let first_inner_list_len : Yojson.Safe.t option -> Yojson.Safe.t =
  let inner_len fields =
    List.find_map
      (function
        | _key, `List inner -> Some (List.length inner)
        | _key, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _)
          -> None)
      fields
  in
  function
  | Some (`List (`Assoc first :: _)) ->
    (match inner_len first with
     | Some n -> `Int n
     | None -> `String "<n/a>")
  | Some (`List [])
  | Some
      (`List ((`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) :: _))
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _)
  | None -> `String "<n/a>"
;;

let json_is_present : Yojson.Safe.t -> bool = function
  | `Null -> false
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _ -> true
;;

(* A rejected POST body can embed base64 media; parsing it whole on the 4xx
   failure path adds allocation and latency for no diagnostic gain. Above this
   size the parse is skipped and only the byte count is reported. 64 KiB holds a
   text-only chat request (messages, tools, options) while excluding
   media-laden bodies. *)
let max_profiled_body_bytes = 64 * 1024

let request_body_shape_profile (body : string) : Yojson.Safe.t =
  if String.length body > max_profiled_body_bytes
  then
    (* Oversized: skip the full parse. [parseable] is [false] because no parse
       was attempted; [skipped_oversized] records the reason so a consumer does
       not read it as a malformed body. *)
    `Assoc
      [ "parseable", `Bool false
      ; "body_bytes", `Int (String.length body)
      ; "skipped_oversized", `Bool true
      ]
  else (
    match Json_util.from_string_bounded_exn body with
    | exception (Yojson.Json_error _ | Yojson.Safe.Util.Type_error _) ->
      `Assoc [ "parseable", `Bool false; "body_bytes", `Int (String.length body) ]
    | `Assoc fields ->
      let has key = List.mem_assoc key fields in
      (* [field] collapses absent-or-null; [List.assoc_opt] is used directly
         where absent must be told apart from present-null (see the label
         helpers above). *)
      let field key = if has key then List.assoc key fields else `Null in
      let messages_field = List.assoc_opt "messages" fields in
      let role_of_message : Yojson.Safe.t -> Yojson.Safe.t = function
        | `Assoc mfields ->
          (match List.assoc_opt "role" mfields with
           | Some (`String r) -> `String r
           | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _)
             -> `String "<non-string-role>"
           | None -> `String "<no-role>")
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
          `String "<non-object>"
      in
      (* Roles are reported only when [messages] is a real list; an absent or
         non-list [messages] carries no role sequence to report. *)
      let message_roles_field =
        match messages_field with
        | Some (`List ms) -> [ "message_roles", `List (List.map role_of_message ms) ]
        | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _)
        | None -> []
      in
      let response_format_type =
        match field "response_format" with
        | `Assoc rf ->
          (match List.assoc_opt "type" rf with
           | Some (`String t) -> `String t
           | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _)
             -> `String "<non-string-type>"
           | None -> `String "<no-type>")
        | `Null -> `Null
        | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
          `String "<non-object>"
      in
      let stream =
        match field "stream" with
        | `Bool b -> `Bool b
        | `Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _ -> `Null
      in
      (* [List.assoc]/[List.mem_assoc] keep only the first binding, so a body
         with duplicate top-level keys — itself a rejection class — would profile
         as if deduped. Report every key that occurs more than once. *)
      let duplicate_keys =
        let names = List.map fst fields in
        `List
          (List.filter_map
             (fun name ->
                let count = List.length (List.filter (String.equal name) names) in
                if count > 1
                then Some (`Assoc [ "name", `String name; "count", `Int count ])
                else None)
             (List.sort_uniq String.compare names))
      in
      (* Every top-level key NAME present, so a rejection caused by an
         unrecognised or misspelled field is diagnosable even though it is not
         one of the typed fields below. Key names are our own serialisation
         vocabulary (schema), not request TEXT, so this leaks no user content.
         Reporting the full key set also makes the profile schema-agnostic
         rather than a curated per-provider key list: the typed fields are
         richer detail on commonly-relevant keys, not the limit of what is
         seen. *)
      let top_level_keys =
        `List
          (List.map
             (fun name -> `String name)
             (List.sort_uniq String.compare (List.map fst fields)))
      in
      `Assoc
        ([ "parseable", `Bool true
         ; "body_bytes", `Int (String.length body)
         ; "top_level_keys", top_level_keys
         ; "model", string_field_label (List.assoc_opt "model" fields)
         ; "message_count", list_len_field_label messages_field
         ]
         @ message_roles_field
         @ [ "contents_count", list_len_field_label (List.assoc_opt "contents" fields)
           ; "input_count", list_len_field_label (List.assoc_opt "input" fields)
           ; "tool_count", list_len_field_label (List.assoc_opt "tools" fields)
           ; ( "tool_first_inner_count"
             , first_inner_list_len (List.assoc_opt "tools" fields) )
           ; "response_format_type", response_format_type
           ; ( "reasoning_effort"
             , string_field_label (List.assoc_opt "reasoning_effort" fields) )
           ; "thinking_present", `Bool (json_is_present (field "thinking"))
           ; "max_tokens_present", `Bool (has "max_tokens")
           ; "stream", stream
           ; "duplicate_keys", duplicate_keys
           ])
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      `Assoc
        [ "parseable", `Bool true
        ; "body_bytes", `Int (String.length body)
        ; "top_level", `String "<non-object>"
        ])
;;

(* A 4xx whose body names its cause needs no request diagnostics: the body is
   the diagnosis, and [Retry.classify_error] carries it to the caller. This
   profile is for the other 4xx, where the request is the only evidence: an
   edge in front of the origin answering with an empty or non-JSON body
   (cloudflare in front of RunPod on a header line over
   [cdn_per_header_limit_bytes], 2026-05-31; ollama.com/v1 "Bad Request" with
   no detail, 2026-07-18). It names the header sizes (values omitted: they may
   carry credentials) and the request body's shape (message and tool-argument
   text omitted: it may carry user content and does not distinguish an
   accepted shape from a rejected one). Header contents are runtime-dependent,
   so this names the offending header when a real failure recurs rather than
   guessing a size before send.

   Firing on every 4xx put two WARN lines and a fixed explanation paragraph
   under each rate limit, a 429 saying "weekly usage limit" in its own body
   (2026-09-09), which repeated what the body already said. The gate is the
   body, not the status: a 429 with an empty body still profiles, a 400 with a
   structured message does not. A 4xx whose body cannot be read at all (over
   [Api_common.max_response_body], or the transport dropped mid-body) leaves
   no profile: that failure is reported on its own path, and without the body
   there is nothing to gate on. *)
let response_body_is_opaque response_body =
  Option.is_none (Api_common.error_message_of_body response_body)
;;

let profile_opaque_client_error
      ~url
      ~code
      ~resp_headers
      ~request_headers
      ~request_body
      ~response_body
  =
  if code >= 400 && code < 500 && response_body_is_opaque response_body
  then (
    let opt = function
      | Some s -> `String s
      | None -> `Null
    in
    let total =
      List.fold_left (fun acc h -> acc + header_line_bytes h) 0 request_headers
    in
    let json =
      `Assoc
        [ "event", `String "http_client_4xx_opaque_response"
        ; "url", `String (Api_common.sanitize_url_for_log url)
        ; "status", `Int code
        ; "response_server", opt (Http.Header.get resp_headers "server")
        ; "cf_ray", opt (Http.Header.get resp_headers "cf-ray")
        ; "response_body_bytes", `Int (String.length response_body)
        ; "request_header_count", `Int (List.length request_headers)
        ; "total_request_header_bytes", `Int total
        ; "max_single_header_bytes", `Int (max_single_header_bytes request_headers)
        ; "cdn_per_header_limit_bytes", `Int cdn_per_header_limit_bytes
        ; "header_sizes", `List (header_size_profile request_headers)
        ; "request_shape", request_body_shape_profile request_body
        ]
    in
    Diag.warn "http_client" "%s" (Yojson.Safe.to_string json))
;;
