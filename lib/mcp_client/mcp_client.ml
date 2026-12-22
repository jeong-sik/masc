(** See mcp_client.mli. *)

type tool = {
  name : string;
  description : string;
  input_schema : Yojson.Safe.t;
  output : Mcp_output_contract.t;
  read_only : bool option;
}

type tool_result = {
  is_error : bool;
  text : string;
  contract : Mcp_output_contract.t;
  content : Yojson.Safe.t;
  structured_content : Yojson.Safe.t option;
}

type send_error =
  | Uncertain of string
  | Unsent of string
  | Unsendable of string

module Server_text = struct
  type t = String_util.truncation

  let max_bytes = 4096

  let of_string text =
    String_util.utf8_safe ~max_bytes
      ~suffix:(Printf.sprintf " [cut: %d bytes in all]" (String.length text))
      text

  let to_string = String_util.to_string
end

type error =
  | Transport of string
  | Unsent of string
  | Unsendable of string
  | Unauthorized of { resource_metadata : string option }
  | Http of
      { status : int
      ; body : Server_text.t
      ; www_authenticate : string list
      ; bearer_error : string option
      ; required_scope : string option
      ; resource_metadata : string option
      }
  | Rpc of
      { code : int
      ; message : Server_text.t
      ; data : Yojson.Safe.t option
      ; http_status : int option
      }
  | Input_required of
      { input_requests : Yojson.Safe.t option
      ; request_state : string option
      }
  | Tool_schema_changed
  | Tool_not_in_catalog
  | Before_tool_call of error
  | Malformed of Server_text.t

let rec error_to_string = function
  | Transport detail -> Printf.sprintf "the request did not complete: %s" detail
  | Unsent detail -> Printf.sprintf "the request was not sent: %s" detail
  | Unsendable detail ->
    Printf.sprintf "the request was not sent, and will not be until this is fixed: %s" detail
  | Unauthorized { resource_metadata } ->
    (match resource_metadata with
     | Some url ->
       Printf.sprintf
         "the server refused this token; it says how to get one at %s" url
     | None -> "the server refused this token and said nothing about how to get one")
  | Http { status; body; required_scope; _ } ->
    (match required_scope with
     | Some scope ->
       Printf.sprintf "the server answered HTTP %d (required scope: %s): %s" status scope
         (Server_text.to_string body)
     | None ->
       Printf.sprintf "the server answered HTTP %d: %s" status (Server_text.to_string body))
  | Rpc { code; message; _ } ->
    Printf.sprintf "the server refused the call (%d): %s" code (Server_text.to_string message)
  | Input_required _ ->
    "the server requires additional input; the operation has not completed"
  | Tool_schema_changed ->
    "the tool schema changed since approval (input schema or read-only status)"
  | Tool_not_in_catalog ->
    "the tool is absent from the current catalog"
  | Before_tool_call error ->
    "the tool request was not sent: " ^ error_to_string error
  | Malformed detail ->
    Printf.sprintf "the server's answer could not be read: %s" (Server_text.to_string detail)

let malformed detail = Malformed (Server_text.of_string detail)

type scope_challenge = { required_scope : string option }

let insufficient_scope_challenge = function
  | Http { status = 403; bearer_error = Some "insufficient_scope"; required_scope; _ } ->
    Some { required_scope }
  | Transport _ | Unsent _ | Unsendable _ | Unauthorized _ | Http _ | Rpc _
  | Input_required _ | Tool_schema_changed | Tool_not_in_catalog
  | Before_tool_call _ | Malformed _ -> None

type post = {
  deadline_s : float;
  send :
    deadline:Monotonic_deadline.t ->
    url:string ->
    headers:(string * string) list ->
    body:string ->
    (Masc_http_client.response, send_error) result;
}

let operation_deadline post = Monotonic_deadline.after ~seconds:post.deadline_s

let check_deadline deadline =
  if Monotonic_deadline.passed deadline
  then Error (Transport "MCP operation deadline expired")
  else Ok ()

(* Catalog pages, the tool request and explicit continuations use the same
   monotonic deadline. Handshake requests each get their own window. The
   attempt watchdog does not watch an in-flight tool, so the sender must
   bound the actual request by the time remaining, including fractions. *)
let http_post ~clock ~deadline_s : post =
  { deadline_s
  ; send = (fun ~deadline ~url ~headers ~body ->
      let timeout_sec = min deadline_s (Monotonic_deadline.remaining_seconds deadline) in
      if timeout_sec <= 0. then Error (Uncertain "MCP operation deadline expired")
      else
        Masc_http_client.post_response_sync ~clock ~timeout_sec ~url ~headers ~body ()
        |> Result.map_error (fun detail -> Uncertain detail))
  }

(* Who writes the Authorization header: this client from a token it holds,
   the post, which keeps the credential where the request is sent from, or
   nobody, because the server asks for no credential at all. *)
type authorization = Bearer of string | By_transport | Anonymous

type era = Legacy | Modern

type catalog_binding = { input_schema : Yojson.Safe.t; read_only : bool option }
type catalog_authority = Unbound | Bound of catalog_binding option

type request_ids =
  { list_used : bool Atomic.t
  ; call_used : bool Atomic.t
  ; next : int Atomic.t
  }

let request_ids () =
  { list_used = Atomic.make false; call_used = Atomic.make false; next = Atomic.make 4 }

let next_request_id ids ~slot ~primary =
  if Atomic.compare_and_set slot false true then
    primary
  else Atomic.fetch_and_add ids.next 1

type t = {
  url : string;
  authorization : authorization;
  session : string option;
  protocol_version : string;
  era : era;
  client_info : Yojson.Safe.t;
  user_agent : string option;
  (* Each verified list-change notification rotates this cell. An
     enumeration started earlier can only publish to the retired cell,
     including when it started with an empty cache. *)
  tools : tool list option Atomic.t Atomic.t;
  request_ids : request_ids;
  changes : Mcp_client_listen.capabilities;
  offers : Mcp_client_offer.features;
}

let negotiated_protocol_version t = t.protocol_version
let session_id t = t.session
let cached_tools t =
  let generation = Atomic.get t.tools in
  let cached = Atomic.get generation in
  if generation == Atomic.get t.tools then cached else None

open Result.Syntax

(* One header name compared without regard to case, because HTTP says so and
   the two servers this has been pointed at disagree about capitalisation. *)
let header_value headers name =
  let wanted = String.lowercase_ascii name in
  List.find_map
    (fun (key, value) ->
      if String.equal (String.lowercase_ascii key) wanted then Some value else None)
    headers

let bearer_challenge_parameters headers =
  let module Challenge = Masc_http_client.Www_authenticate in
  let parameter params wanted =
    List.find_map
      (fun (key, value) ->
        if String.equal (String.lowercase_ascii key) wanted then Some value else None)
      params
  in
  let candidates =
    headers
    |> List.concat_map (fun (name, value) ->
         if not (String.equal (String.lowercase_ascii name) "www-authenticate") then []
         else match Challenge.parse value with
           | Error _ -> []
           | Ok challenges ->
             List.filter_map
               (fun (challenge : Challenge.challenge) ->
                 match challenge.credentials with
                 | Challenge.Params params ->
                   if String.equal (String.lowercase_ascii challenge.scheme) "bearer"
                   then Some params else None
                 | Challenge.Token68 _ -> None)
               challenges)
  in
  let selected =
    match List.find_opt
            (fun params -> parameter params "error" = Some "insufficient_scope")
            candidates with
    | Some _ as selected -> selected
    | None -> List.nth_opt candidates 0
  in
  match selected with
  | None -> None, None, None
  | Some params ->
    parameter params "error", parameter params "scope", parameter params "resource_metadata"

let member key json =
  match json with
  | `Assoc pairs -> List.assoc_opt key pairs
  | _ -> None

let unique_member key json =
  match json with
  | `Assoc fields ->
    (match String_assoc.find key fields with
     | Missing -> Ok None
     | One value -> Ok (Some value)
     | Duplicate -> Error (malformed ("the response repeats " ^ key)))
  | _ -> Error (malformed "the result is not an object")

(* The wire selector has matched the JSON-RPC envelope and its request id.
   A malformed reply to this request carries different evidence from silence. *)
type rpc_failure = Failed of error | Conflicting of error

let selected_result ~refused ~status ~success response =
  match member "result" response, member "error" response with
  | Some (`Assoc _ as result), None -> if success then Ok result else refused ()
  | None, Some error ->
    let field key =
      unique_member key error |> Result.map_error (fun error -> Conflicting error)
    in
    let* code = field "code" in
    let* message = field "message" in
    let* data = field "data" in
    (match code, message with
     | Some (`Int code), Some (`String message) ->
       if success || (status = 400 && List.mem code
             [ -32700; -32600; -32601; -32602; -32603; -32020; -32021; -32022 ])
          || (status = 404 && code = -32601)
       then
         let http_status = if success then None else Some status in
         Error (Failed (Rpc { code; message = Server_text.of_string message; data; http_status }))
       else refused ()
     | _ -> Error (Conflicting (malformed "the JSON-RPC error has no valid code or message")))
  | _ -> Error (Conflicting (malformed "the JSON-RPC result is not an object"))

let headers_for t ~include_protocol_version ~method_ ~name ~extra_headers =
  [ "Content-Type", "application/json"
    (* Both, because either is a legal answer and refusing one would make
       the server's choice into our failure. *)
  ; "Accept", "application/json, text/event-stream"
  ]
  @ (match t.authorization with
     | Bearer token -> [ "Authorization", "Bearer " ^ token ]
     | By_transport | Anonymous -> [])
  @ (if include_protocol_version
     then [ "MCP-Protocol-Version", t.protocol_version ]
     else [])
  @ (match t.era with
     | Legacy -> []
     | Modern ->
       [ "Mcp-Method", method_ ]
       @ (match name with
          | None -> []
          | Some value -> [ "Mcp-Name", Mcp_transport_protocol.encode_header_value value ]))
  @ (match t.session with
     | Some session -> [ "Mcp-Session-Id", session ]
     | None -> [])
  @ (match t.user_agent with
     | Some ua -> [ "User-Agent", ua ]
     | None -> [])
  @ extra_headers

(* The answer as it arrived. A refused answer keeps its whole body here, so
   [rpc] can read a JSON-RPC error out of a 400 or 404; [refusal] is where the
   body becomes a bounded excerpt. *)
let send_request ?deadline ~post t ~include_protocol_version ~method_ ~name ~extra_headers ~body =
  let deadline = match deadline with
    | Some deadline -> deadline
    | None -> operation_deadline post
  in
  let* () = check_deadline deadline in
  match post.send ~deadline ~url:t.url
          ~headers:(headers_for t ~include_protocol_version ~method_ ~name ~extra_headers) ~body with
  | Error (Uncertain detail) -> Error (Transport detail)
  | Error (Unsent detail : send_error) -> Error (Unsent detail : error)
  | Error (Unsendable detail : send_error) -> Error (Unsendable detail : error)
  | Ok response -> Ok response

let answered response =
  let status = response.Masc_http_client.status in
  status >= 200 && status < 300

(* A non-2xx answer as an error value. *)
let refusal response =
  let status = response.Masc_http_client.status in
  if status = 401
  then
    Unauthorized
      { resource_metadata =
          (* RFC 9728 5.1: the Bearer challenge names where this
             server's protected-resource metadata lives. Worth carrying
             up, because it is what an OAuth client would go read
             next. *)
          Masc_http_client.Www_authenticate.resource_metadata_of_headers
            response.Masc_http_client.headers
      }
  else
    let headers = response.Masc_http_client.headers in
    let www_authenticate =
      List.filter_map
        (fun (name, value) ->
          if String.equal (String.lowercase_ascii name) "www-authenticate"
          then Some value else None)
        headers
    in
    let bearer_error, required_scope, resource_metadata =
      bearer_challenge_parameters headers
    in
    Http
      { status
      ; body = Server_text.of_string response.Masc_http_client.body
      ; www_authenticate
      ; bearer_error
      ; required_scope
      ; resource_metadata
      }

let request ?deadline ~post t ~include_protocol_version ~method_ ~name ~extra_headers ~body =
  let* response =
    send_request ?deadline ~post t ~include_protocol_version ~method_ ~name ~extra_headers ~body
  in
  if answered response then Ok response else Error (refusal response)

let default_client_name = "MASC"
let default_client_title = "MASC"

let trimmed_or_default ~default value =
  let trimmed = String.trim value in
  if String.equal trimmed "" then default else trimmed

let normalize_user_agent = function
  | None -> None
  | Some value ->
    let trimmed = String.trim value in
    if String.equal trimmed "" then None else Some trimmed

let client_info_of ~client_name ~client_title =
  `Assoc
    [ "name", `String (trimmed_or_default ~default:default_client_name client_name)
    ; "title", `String (trimmed_or_default ~default:default_client_title client_title)
    ; "version", `String Build_version.current
    ]

let rpc_body t ~capabilities ~id ~method_ ~params =
  let params =
    match t.era, params with
    | Modern, `Assoc fields ->
      `Assoc
        (fields @ [ "_meta", `Assoc
          [ Mcp_transport_protocol.protocol_version_meta_key, `String t.protocol_version
          ; Mcp_transport_protocol.client_capabilities_meta_key, capabilities
          ; "io.modelcontextprotocol/clientInfo", t.client_info
          ] ])
    | (Legacy, _) | (Modern, _) -> params
  in
  Yojson.Safe.to_string
      (`Assoc
        [ "jsonrpc", `String "2.0"
        ; "id", `Int id
        ; "method", `String method_
        ; "params", params
        ])

let listen ~transport ~max_frame_bytes ~resources ~on_closing ~on_event t =
  let module Feed = Mcp_client_listen in
  let requested = Feed.select t.changes ~resources in
  match t.era, t.authorization with
  | Legacy, _ | Modern, (By_transport | Anonymous) -> Feed.Unsupported
  | Modern, Bearer _ ->
    if requested = Mcp_transport_protocol.empty_subscription_filter then Feed.Unsupported else
    let id = Atomic.fetch_and_add t.request_ids.next 1 in
    let method_ = Mcp_transport_protocol.Method.(to_string Subscriptions_listen) in
    let headers = headers_for t ~include_protocol_version:true ~method_ ~name:None ~extra_headers:[] in
    let params = `Assoc ["notifications", Mcp_transport_protocol.subscription_filter_to_json requested] in
    let body = rpc_body t ~capabilities:(`Assoc []) ~id ~method_ ~params in
    let deliver event =
      (match event with
       | Feed.Tools_changed -> Atomic.set t.tools (Atomic.make None)
       | Acknowledged _ | Resources_changed | Prompts_changed | Resource_updated _ -> ());
      on_event event
    in
    Feed.run ~transport ~max_frame_bytes ~url:t.url ~headers ~body ~id ~requested ~on_closing ~on_event:deliver

let rpc_attempt ?discovery_version ?deadline ?(capabilities = `Assoc []) ~extra_headers ~post t ~include_protocol_version ~id ~method_ ~params =
  let name =
    match method_ with
    | "tools/call" | "prompts/get" -> (match member "name" params with Some (`String name) -> Some name | _ -> None)
    | "resources/read" -> (match member "uri" params with Some (`String uri) -> Some uri | _ -> None)
    | _ -> None
  in
  let body = rpc_body t ~capabilities ~id ~method_ ~params in
  let* response =
    send_request ?deadline ~post t ~include_protocol_version ~method_ ~name ~extra_headers ~body
    |> Result.map_error (fun error -> Failed error)
  in
  let status = response.Masc_http_client.status in
  let success = answered response in
  let refused () = Error (Failed (refusal response)) in
  if not success && not (t.era = Modern && (status = 400 || status = 404)) then refused ()
  else
    let module Wire = Mcp_transport_protocol in
    (* Earlier peers can return a JSON-RPC refusal without a media type.
       Read the whole reply before [refusal] truncates an HTTP diagnostic. *)
    let headers =
      if success || Wire.Http_negotiation.response_media response.headers <> None
      then response.headers
      else [ "content-type", "application/json" ]
    in
    let discovery_version = if status = 400 then discovery_version else None in
    match Wire.select_http_reply ?discovery_version ~id:(`Int id) ~headers response.body with
    | No_reply detail -> if success then Error (Failed (malformed detail)) else refused ()
    | Conflicting_reply detail -> Error (Conflicting (malformed detail))
    | Selected json ->
      let* result = selected_result ~refused ~status ~success json in
      Ok (response, result)

let rpc ?deadline ?capabilities ~extra_headers ~post t ~include_protocol_version ~id ~method_ ~params =
  rpc_attempt ?deadline ?capabilities ~extra_headers ~post t ~include_protocol_version ~id ~method_ ~params
  |> Result.map_error (function Failed error | Conflicting error -> error)

let notify ~post t ~method_ =
  let body =
    Yojson.Safe.to_string
      (`Assoc
        [ "jsonrpc", `String "2.0"
        ; "method", `String method_
        ; "params", `Assoc []
        ])
  in
  Result.map (fun _ -> ())
    (request ~post t ~include_protocol_version:true ~method_ ~name:None ~extra_headers:[] ~body)

(* The first published revision, accepted in an initialize answer but never
   offered, and never served by masc's own server: the shared list in
   Mcp_transport_protocol is what that server takes, so the revision lives
   here. z.ai's web search server names it whatever is offered (seen
   2026-12-19), and answers initialized, tools/list and tools/call sent
   with [MCP-Protocol-Version: 2024-11-05].

   The answer shows the transport. Under 2024-11-05's HTTP+SSE transport
   every server message, results included, is an event on the separate SSE
   stream the client opened, so an initialize result in the POST's own
   answer comes from a Streamable HTTP server. The requests this client
   sends next have the same fields in 2024-11-05; what later revisions
   added to the answers (tool annotations, outputSchema, structuredContent)
   is optional in every revision read here. *)
let first_published_protocol_version = "2024-11-05"

(* The one answer to "can the initialize handshake settle on this
   revision": what connect_legacy keeps from an initialize answer, and what
   a server's server/discover list or -32022 refusal has to name before the
   probe falls back to initialize. *)
let accepts_initialize_answer version =
  String.equal version first_published_protocol_version
  || (Mcp_transport_protocol.is_supported_protocol_version version
      && not (Mcp_transport_protocol.is_stateless_protocol_version version))

let connect_legacy ~client_info ~user_agent ~post ~url ~authorization () =
  let offered = Mcp_transport_protocol.default_protocol_version in
  let opening =
    { url
    ; authorization
    ; session = None
    ; protocol_version = offered
    ; era = Legacy
    ; client_info
    ; user_agent
    ; tools = Atomic.make (Atomic.make None)
    ; request_ids = request_ids ()
    ; changes = Mcp_client_listen.none
    ; offers = Mcp_client_offer.no_features
    }
  in
  let* response, result =
    rpc ~extra_headers:[] ~post opening ~include_protocol_version:false ~id:1 ~method_:"initialize"
      ~params:
        (`Assoc
          [ "protocolVersion", `String offered
          ; "capabilities", `Assoc []
          ; "clientInfo", opening.client_info
          ])
  in
  (* The server's answer, not what we offered. A server that names a version
     this build does not know is refused here rather than being talked to in
     a dialect neither side agreed on. *)
  let* protocol_version =
    let* version = unique_member "protocolVersion" result in
    match version with
    | Some (`String version) when accepts_initialize_answer version -> Ok version
    | Some (`String version) ->
      Error
        (malformed
           (Printf.sprintf "the server negotiated %S, which this build does not speak"
              version))
    | Some _ | None ->
      Error (malformed "the initialize answer carries no protocolVersion")
  in
  let session =
    header_value response.Masc_http_client.headers "mcp-session-id"
  in
  let connected =
    { opening with session; protocol_version; offers = Mcp_client_offer.features_of_result result }
  in
  let* () = notify ~post connected ~method_:"notifications/initialized" in
  Ok connected

let preferred_modern_version available =
  List.find_opt
    (fun version ->
       Mcp_transport_protocol.is_stateless_protocol_version version && available version)
    Mcp_transport_protocol.supported_protocol_versions

type negotiation = Stateless of string | Initialize | No_match | Invalid_versions

(* Discovery and a version refusal express the same choice. Only a refusal
   excludes modern versions we have already tried. *)
let select_protocol ~tried versions =
  let rec collect available = function
    | `String version :: rest -> collect (version :: available) rest
    | _ :: _ -> Invalid_versions
    | [] ->
      (match preferred_modern_version (fun v -> List.mem v available && not (List.mem v tried)) with
       | Some version -> Stateless version
       | None when List.exists accepts_initialize_answer available -> Initialize
       | None -> No_match)
  in
  collect [] versions

let probe ~client_info ~user_agent ~post ~url ~authorization ~legacy_fallback =
  let fallback () = Ok None in
  let ambiguous error = if legacy_fallback then fallback () else Error error in
  match preferred_modern_version (fun _ -> true) with
  | None -> fallback ()
  | Some initial_version ->
    let rec probe version tried =
    let opening = { url; authorization; session = None; protocol_version = version; era = Modern; client_info; user_agent; tools = Atomic.make (Atomic.make None); request_ids = request_ids (); changes = Mcp_client_listen.none; offers = Mcp_client_offer.no_features } in
    match rpc_attempt ~discovery_version:version ~extra_headers:[] ~post opening ~include_protocol_version:true ~id:1
            ~method_:"server/discover" ~params:(`Assoc []) with
    | Ok (_, result) ->
      let* supported = unique_member "supportedVersions" result in
      (match supported with
       | Some (`List versions) ->
         let* result_type = unique_member "resultType" result in
         let* capabilities = unique_member "capabilities" result in
         (match result_type, capabilities with
          | Some (`String "complete"), Some (`Assoc _) ->
            (match select_protocol ~tried:[] versions with
             | Stateless protocol_version ->
               Ok (Some { opening with protocol_version
                         ; changes = Mcp_client_listen.offered result
                         ; offers = Mcp_client_offer.features_of_result result })
             | Initialize -> fallback ()
             | No_match -> Error (malformed "the server offers no supported MCP version")
             | Invalid_versions -> Error (malformed "server/discover has a non-string version"))
          | _ -> Error (malformed "server/discover returned an invalid result"))
       | Some _ -> Error (malformed "server/discover has a non-list supportedVersions")
       | None -> ambiguous (malformed "server/discover returned no supportedVersions"))
    | Error (Conflicting error) -> Error error
    | Error (Failed error) ->
      match error with
      | Rpc { code = -32022; data = Some (`Assoc fields); _ } ->
        let requested =
          match String_assoc.find "requested" fields with
          | Missing -> true
          | One (`String requested) -> String.equal requested version
          | Duplicate | One _ -> false
        in
        (match String_assoc.unique "supported" fields with
         | Some (`List versions) when requested ->
           (match select_protocol ~tried versions with
            | Stateless next -> probe next (next :: tried)
            | Initialize -> fallback ()
            | No_match | Invalid_versions -> Error error)
         | Some _ | None -> Error error)
      | Rpc { code = (-32020 | -32021 | -32022); _ }
      | Rpc { code = -32601; http_status = Some 404; _ } -> Error error
      | Rpc { code = -32601; _ } -> fallback ()
      | Http { status = (400 | 404); _ } | Rpc _ | Malformed _ -> ambiguous error
      | Transport _ | Unsent _ | Unsendable _ | Unauthorized _ | Http _ | Input_required _
      | Tool_schema_changed | Tool_not_in_catalog | Before_tool_call _ -> Error error
    in
    probe initial_version [ initial_version ]

let discover_changes ?(client_name = default_client_name)
    ?(client_title = default_client_title) ?user_agent ~post ~url ~access_token () =
  let client_info = client_info_of ~client_name ~client_title in
  let user_agent = normalize_user_agent user_agent in
  probe ~client_info ~user_agent ~post ~url ~authorization:(Bearer access_token)
    ~legacy_fallback:false

let connect_with ~client_name ~client_title ~user_agent ~post ~url ~authorization () =
  let client_info = client_info_of ~client_name ~client_title in
  let user_agent = normalize_user_agent user_agent in
  let* discovered =
    probe ~client_info ~user_agent ~post ~url ~authorization ~legacy_fallback:true
  in
  match discovered with
  | Some client -> Ok client
  | None -> connect_legacy ~client_info ~user_agent ~post ~url ~authorization ()

let connect ?(client_name = default_client_name) ?(client_title = default_client_title)
    ?user_agent ~post ~url ~access_token () =
  connect_with ~client_name ~client_title ~user_agent ~post ~url
    ~authorization:(Bearer access_token) ()

let connect_authorized_by_transport ?(client_name = default_client_name)
    ?(client_title = default_client_title) ?user_agent ~post ~url () =
  connect_with ~client_name ~client_title ~user_agent ~post ~url
    ~authorization:By_transport ()

let connect_anonymous ?(client_name = default_client_name)
    ?(client_title = default_client_title) ?user_agent ~post ~url () =
  connect_with ~client_name ~client_title ~user_agent ~post ~url
    ~authorization:Anonymous ()

type header_kind = Header_string | Header_integer | Header_boolean

type header_binding = { header_name : string; path : string list; kind : header_kind }

let valid_header_name name =
  let token_char = function
    | 'a'..'z' | 'A'..'Z' | '0'..'9'
    | '!' | '#' | '$' | '%' | '&' | '\'' | '*' | '+' | '-' | '.'
    | '^' | '_' | '`' | '|' | '~' -> true
    | _ -> false
  in
  String.length name > 0 && String.for_all token_char name

(* Only a chain of [properties] reaches a header annotation. The other
   JSON Schema keywords below contain schemas too, but cannot create a
   statically addressable argument path. Literal data such as [default] or
   [examples] is not interpreted as a schema. *)
let header_bindings schema =
  let schema_fields =
    [ "items"; "contains"; "additionalProperties"; "unevaluatedProperties";
      "propertyNames"; "not"; "if"; "then"; "else"; "contentSchema";
      "unevaluatedItems"; "additionalItems" ]
  in
  let schema_arrays = [ "allOf"; "anyOf"; "oneOf"; "prefixItems" ] in
  let schema_maps = [ "$defs"; "definitions"; "patternProperties"; "dependentSchemas"; "dependencies" ] in
  let rec scan reachable path bindings json =
    match json with
    | `Assoc fields ->
      let* bindings =
        match List.assoc_opt "x-mcp-header" fields with
        | None -> Ok bindings
        | Some (`String header_name) when reachable && path <> [] && valid_header_name header_name ->
          let* kind =
            match List.assoc_opt "type" fields with
            | Some (`String "string") -> Ok Header_string
            | Some (`String "integer") -> Ok Header_integer
            | Some (`String "boolean") -> Ok Header_boolean
            | Some _ | None -> Error "a header parameter must have a primitive type"
          in
          if List.exists
               (fun binding -> String.equal (String.lowercase_ascii binding.header_name)
                   (String.lowercase_ascii header_name)) bindings
          then Error "duplicate x-mcp-header name"
          else Ok ({ header_name; path; kind } :: bindings)
        | Some _ -> Error "invalid or unreachable x-mcp-header annotation"
      in
      List.fold_left
        (fun accumulated (key, value) ->
          let* bindings = accumulated in
          if String.equal key "properties" then
            (match value with
             | `Assoc properties ->
               List.fold_left
                 (fun acc (property, child) ->
                   let* bindings = acc in
                   scan reachable (path @ [ property ]) bindings child)
                 (Ok bindings) properties
             | _ -> Ok bindings)
          else if List.mem key schema_fields then scan false path bindings value
          else if List.mem key schema_arrays then
            (match value with
             | `List children ->
               List.fold_left (fun acc child -> let* bindings = acc in scan false path bindings child)
                 (Ok bindings) children
             | _ -> Ok bindings)
          else if List.mem key schema_maps then
            (match value with
             | `Assoc children ->
               List.fold_left (fun acc (_, child) -> let* bindings = acc in scan false path bindings child)
                 (Ok bindings) children
             | _ -> Ok bindings)
          else Ok bindings)
        (Ok bindings) fields
    | `List children ->
      List.fold_left
        (fun acc child -> let* bindings = acc in scan false path bindings child)
        (Ok bindings) children
    | _ -> Ok bindings
  in
  scan true [] [] schema

let headers_for_arguments bindings arguments =
  let rec at_path value = function
    | [] -> Some value
    | key :: rest -> Option.bind (member key value) (fun child -> at_path child rest)
  in
  let safe_integer value =
    let bound = 9007199254740991L in
    match Int64.of_string_opt value with
    | Some number when Int64.compare number (Int64.neg bound) >= 0
                       && Int64.compare number bound <= 0 -> Some (Int64.to_string number)
    | Some _ | None -> None
  in
  List.fold_left
    (fun acc binding ->
      let* headers = acc in
      match at_path arguments binding.path with
      | None | Some `Null -> Ok headers
      | Some value ->
        let converted =
          match binding.kind with
          | Header_string -> (match value with `String s -> Some s | _ -> None)
          | Header_boolean -> (match value with `Bool b -> Some (string_of_bool b) | _ -> None)
          | Header_integer ->
            (match value with
             | `Int i -> safe_integer (string_of_int i)
             | `Intlit s -> safe_integer s
             | `Float f when Float.is_finite f && Float.floor f = f
                              && f >= -9007199254740991.
                              && f <= 9007199254740991. -> Some (Printf.sprintf "%.0f" f)
             | _ -> None)
        in
        (match converted with
         | None -> Error ("invalid value for header parameter " ^ binding.header_name)
         | Some value ->
           Ok (("Mcp-Param-" ^ binding.header_name,
                Mcp_transport_protocol.encode_header_value value) :: headers)))
    (Ok []) bindings

(* JSON objects are unordered. Duplicate keys are not an unambiguous schema
   identity and therefore cannot authorize a routing decision. *)
let rec same_json left right =
  match left, right with
  | `Assoc left_fields, `Assoc right_fields ->
    let unique fields =
      List.length fields = List.length (List.sort_uniq String.compare (List.map fst fields))
    in
    unique left_fields && unique right_fields
    && List.length left_fields = List.length right_fields
    && List.for_all
         (fun (key, value) ->
           match List.assoc_opt key right_fields with
           | None -> false
           | Some other -> same_json value other)
         left_fields
  | `List left_values, `List right_values ->
    List.length left_values = List.length right_values
    && List.for_all2 same_json left_values right_values
  | `Int integer, `Intlit literal | `Intlit literal, `Int integer ->
    Int64.of_string_opt literal = Some (Int64.of_int integer)
  | `Int integer, `Float value | `Float value, `Int integer ->
    Float.is_finite value && Float.floor value = value
    && value >= -9007199254740991. && value <= 9007199254740991.
    && Int64.of_float value = Int64.of_int integer
  | `Intlit literal, `Float value | `Float value, `Intlit literal ->
    Float.is_finite value && Float.floor value = value
    && value >= -9007199254740991. && value <= 9007199254740991.
    && Int64.of_string_opt literal = Some (Int64.of_float value)
  | (`Assoc _ | `List _), _ | _, (`Assoc _ | `List _) -> false
  | _ -> left = right

let tool_of_json ~era json =
  match unique_member "name" json, Mcp_output_contract.of_tool json with
  | Ok (Some (`String name)), Some output when String.trim name <> "" ->
    let description =
      match member "description" json with
      | Some (`String description) -> description
      | Some _ | None -> ""
    in
    let input_schema =
      match member "inputSchema" json with
      | Some schema -> schema
      (* A tool that declares no schema takes no arguments; saying so beats
         handing a runtime a tool it cannot describe. *)
      | None ->
        (match era with
         | Legacy -> `Assoc [ "type", `String "object"; "properties", `Assoc [] ]
         | Modern -> `Null)
    in
    let read_only =
      match member "annotations" json with
      | None -> None
      | Some annotations -> (
        match annotations with
        | `Assoc pairs -> (
          match List.assoc_opt "readOnlyHint" pairs with
          | Some (`Bool value) -> Some value
          (* Present but not a boolean is the server saying something this
             cannot read. Silence and nonsense both mean "did not say". *)
          | Some _ | None -> None)
        | _ -> None)
    in
    (match era with
     | Legacy -> Some { name; description; input_schema; output; read_only }
     | Modern ->
       (match header_bindings input_schema with
        | Error _ -> None
        | Ok _ ->
          (match input_schema with
           | `Assoc fields when List.assoc_opt "type" fields = Some (`String "object") ->
             Some { name; description; input_schema; output; read_only }
           | _ -> None)))
  | (Error _ | Ok _), _ -> None

(* Revision 2026-07-28 gives every result a [resultType]; an earlier
   revision gives none. Only a complete result is read here. *)
let complete_result t ~method_ result =
  let* result_type = unique_member "resultType" result in
  match t.era, result_type with
  | Legacy, None | (Legacy | Modern), Some (`String "complete") -> Ok ()
  | Modern, None | (Legacy | Modern), Some _ ->
    Error (malformed (method_ ^ " did not return a complete result"))

let list_tools_with_deadline ~post ~deadline t =
  let generation = Atomic.get t.tools in
  let current () =
    if generation == Atomic.get t.tools then Ok ()
    else Error (Transport "the remote tool list changed during discovery")
  in
  (* tools/call carries only a name. Count names before filtering out app-only
     and malformed entries, including earlier pages of this enumeration. *)
  let names = Hashtbl.create 32 in
  let observe = function
    | `Assoc fields ->
        List.iter (function
          | "name", `String name -> Hashtbl.replace names name (not (Hashtbl.mem names name))
          | _ -> ()) fields
    | _ -> () in
  let rec pages cursor acc =
    let* () = current () in
    let params =
      match cursor with
      | None -> `Assoc []
      | Some cursor -> `Assoc [ "cursor", `String cursor ]
    in
    let* _, result =
      let id = next_request_id t.request_ids ~slot:t.request_ids.list_used ~primary:2 in
      rpc ~deadline ~extra_headers:[] ~post t ~include_protocol_version:true ~id ~method_:"tools/list"
        ~params
    in
    let* () = check_deadline deadline in
    let* () = complete_result t ~method_:"tools/list" result in
    let* rows =
      let* tools = unique_member "tools" result in
      match tools with
      | Some (`List rows) -> Ok rows
      | Some _ | None -> Error (malformed "the answer carries no tools list")
    in
    List.iter observe rows;
    let acc = List.rev_append (List.filter_map (tool_of_json ~era:t.era) rows) acc in
    let* next = unique_member "nextCursor" result in
    match next with
    | None | Some `Null -> Ok (List.rev acc)
    | Some (`String next) ->
      pages (Some next) acc
    | Some _ -> Error (malformed "tools/list returned a non-string cursor")
  in
  let* tools = pages None [] in
  let tools = List.filter (fun tool -> Hashtbl.find_opt names tool.name = Some true) tools in
  let* () = check_deadline deadline in
  Atomic.set generation (Some tools);
  let* () = current () in
  Ok tools

let list_tools ~post t =
  list_tools_with_deadline ~post ~deadline:(operation_deadline post) t

let offers t = t.offers

let ask ~post ~deadline t ~method_ ~params =
  let id = Atomic.fetch_and_add t.request_ids.next 1 in
  let* _, result =
    rpc ~deadline ~extra_headers:[] ~post t ~include_protocol_version:true ~id ~method_ ~params
  in
  let* () = check_deadline deadline in
  let* () = complete_result t ~method_ result in
  Ok result

(* Every row is read, or the answer is refused naming the method: a list
   with a row left out would look complete to the Keeper reading it. *)
let rows_of ~method_ ~key ~read result =
  let* rows = unique_member key result in
  match rows with
  | Some (`List rows) ->
    List.fold_right
      (fun row acc ->
        let* acc = acc in
        match read row with
        | Ok value -> Ok (value :: acc)
        | Error detail -> Error (malformed (Printf.sprintf "%s: %s" method_ detail)))
      rows (Ok [])
  | Some _ | None -> Error (malformed (Printf.sprintf "%s carries no %s list" method_ key))

(* Every page, under one operation deadline: a server that keeps handing out
   cursors cannot hold the caller past it. *)
let list_pages ~post t ~method_ ~key ~read =
  let deadline = operation_deadline post in
  let rec pages cursor acc =
    let params =
      match cursor with
      | None -> `Assoc []
      | Some cursor -> `Assoc [ "cursor", `String cursor ]
    in
    let* result = ask ~post ~deadline t ~method_ ~params in
    let* rows = rows_of ~method_ ~key ~read result in
    let acc = List.rev_append rows acc in
    let* next = unique_member "nextCursor" result in
    match next with
    | None | Some `Null -> Ok (List.rev acc)
    | Some (`String next) -> pages (Some next) acc
    | Some _ -> Error (malformed (method_ ^ " returned a non-string cursor"))
  in
  pages None []

let list_resources ~post t =
  list_pages ~post t ~method_:"resources/list" ~key:"resources"
    ~read:Mcp_client_offer.resource_of_json

let read_resource ~post t ~uri =
  let method_ = "resources/read" in
  let* result =
    ask ~post ~deadline:(operation_deadline post) t ~method_ ~params:(`Assoc [ "uri", `String uri ])
  in
  rows_of ~method_ ~key:"contents" ~read:Mcp_client_offer.contents_of_json result

let list_prompts ~post t =
  list_pages ~post t ~method_:"prompts/list" ~key:"prompts" ~read:Mcp_client_offer.prompt_of_json

let get_prompt ~post t ~name ~arguments =
  let method_ = "prompts/get" in
  let arguments =
    match Mcp_client_offer.Prompt_arguments.bindings arguments with
    | [] -> []
    | bindings -> [ "arguments", `Assoc (List.map (fun (key, value) -> key, `String value) bindings) ]
  in
  let* result =
    ask ~post ~deadline:(operation_deadline post) t ~method_
      ~params:(`Assoc (("name", `String name) :: arguments))
  in
  Mcp_client_offer.prompt_result_of_json result
  |> Result.map_error (fun detail -> malformed (method_ ^ ": " ^ detail))

(* Text blocks joined; anything else named by its type. A model shown a
   shorter answer than the one that arrived would reason from a gap it
   cannot see. *)
let text_of_content content =
  match content with
  | `List blocks ->
    blocks
    |> List.map (fun block ->
         match member "type" block, member "text" block with
         | Some (`String "text"), Some (`String text) -> text
         | Some (`String kind), _ -> Printf.sprintf "[%s]" kind
         | (Some _ | None), _ -> "[block]")
    |> String.concat "\n"
  | _ -> ""

let call_tool_internal ~post ~deadline ~catalog_authority ~claim_send ~request_state
    ?input_responses ?(forms = false)
    ~refresh_catalog ~observe_tool t ~name ~arguments =
  let generation = Atomic.get t.tools in
  let headers_result =
    let* () = check_deadline deadline in
    match t.era, catalog_authority with
    | Legacy, Unbound ->
      (match Atomic.get generation with
       | None -> Ok ([], Mcp_output_contract.empty)
       | Some tools ->
         (match List.find_opt (fun item -> String.equal item.name name) tools with
          | Some tool -> Ok ([], tool.output)
          | None -> Error Tool_not_in_catalog))
    | (Legacy | Modern), (Unbound | Bound _) ->
      let* () =
        match catalog_authority with
        | Unbound | Bound (Some _) -> Ok ()
        | Bound None -> Error (malformed "the approval does not bind a tool schema")
      in
      let* tools =
        match refresh_catalog, Atomic.get generation with
        | false, Some tools -> Ok tools
        | true, (Some _ | None) | false, None -> list_tools_with_deadline ~post ~deadline t
      in
      (match List.find_opt (fun tool -> String.equal tool.name name) tools with
       | None -> Error Tool_not_in_catalog
       | Some tool ->
         let* () =
           match catalog_authority with
           | Unbound -> Ok ()
           | Bound (Some expected)
             when same_json expected.input_schema tool.input_schema
                  && expected.read_only = tool.read_only -> Ok ()
           | Bound (Some _) -> Error Tool_schema_changed
           | Bound None -> Error (malformed "the approval does not bind a tool schema")
         in
         let* headers = match t.era with
           | Legacy -> Ok []
           | Modern ->
             let* bindings = Result.map_error (fun detail -> malformed detail) (header_bindings tool.input_schema) in
             Result.map_error (fun detail -> malformed detail) (headers_for_arguments bindings arguments)
         in
         observe_tool tool;
         Ok (headers, tool.output))
  in
  let* extra_headers, contract = Result.map_error (fun error -> Before_tool_call error) headers_result in
  let* () = Result.map_error (fun error -> Before_tool_call error) (check_deadline deadline) in
  let* () =
    if generation != Atomic.get t.tools then
      Error (Before_tool_call (Unsent "the remote tool list changed before the tool request"))
    else if claim_send () then Ok ()
    else Error (Before_tool_call (malformed "the continuation was already consumed"))
  in
  let id = next_request_id t.request_ids ~slot:t.request_ids.call_used ~primary:3 in
  let params =
    [ "name", `String name; "arguments", arguments ]
    @ (match request_state with Some state -> [ "requestState", `String state ] | None -> [])
    @ (match input_responses with Some values -> [ "inputResponses", values ] | None -> [])
  in
  let capabilities = if forms then Mcp_client_input.capabilities else `Assoc [] in
  let* _, result =
    rpc ~deadline ~capabilities ~extra_headers ~post t ~include_protocol_version:true ~id ~method_:"tools/call"
      ~params:(`Assoc params)
  in
  let* result_type = unique_member "resultType" result in
  let* () =
    match t.era, result_type with
    | Legacy, None | (Legacy | Modern), Some (`String "complete") -> Ok ()
    | (Legacy | Modern), Some (`String "input_required") ->
      let* input_requests_field = unique_member "inputRequests" result in
      let* input_requests =
        match input_requests_field with
        | None -> Ok None
        | Some (`Assoc _ as requests) -> Ok (Some requests)
        | Some _ -> Error (malformed "inputRequests must be an object")
      in
      let* request_state_field = unique_member "requestState" result in
      let* request_state =
        match request_state_field with
        | None -> Ok None
        | Some (`String state) -> Ok (Some state)
        | Some _ -> Error (malformed "requestState must be a string")
      in
      (match input_requests, request_state with
       | None, None -> Error (malformed "input-required result has no input or state")
       | _ -> Error (Input_required { input_requests; request_state }))
    | Modern, None | (Legacy | Modern), Some _ -> Error (malformed "the resultType is not supported")
  in
  let* content_field = unique_member "content" result in
  let* content =
    match content_field with
    | Some (`List _ as content) -> Ok content
    | None when t.era = Legacy -> Ok (`List [])
    | Some _ | None -> Error (malformed "the tool result has no content array")
  in
  let* is_error_field = unique_member "isError" result in
  let* is_error =
    match is_error_field with
    | Some (`Bool value) -> Ok value
    | None -> Ok false
    | Some _ -> Error (malformed "the tool result has a non-boolean isError")
  in
  let* structured_content = unique_member "structuredContent" result in
  let text = text_of_content content in
  Ok { is_error; text; content; structured_content; contract }

let call_tool ~post ?(catalog_authority = Unbound) t ~name ~arguments =
  call_tool_internal ~post ~deadline:(operation_deadline post)
    ~catalog_authority ~claim_send:(fun () -> true)
    ~request_state:None ~refresh_catalog:false ~observe_tool:(fun _ -> ()) t ~name ~arguments

type state_only_continuation =
  { client : t
  ; name : string
  ; arguments : Yojson.Safe.t
  ; catalog_authority : catalog_authority
  ; request_state : string option
  ; input_requests : Yojson.Safe.t option
  ; consumed : bool Atomic.t
  ; deadline : Monotonic_deadline.t
  }

type state_only_step =
  | Tool_completed of tool_result
  | Tool_continuation of state_only_continuation

type continuation_error =
  | Continuation_consumed
  | Continuation_failed of error

let next_step ~forms ~deadline ~client ~name ~arguments ~catalog_authority = function
  | Ok result -> Ok (Tool_completed result)
  | Error (Input_required { input_requests; request_state } as error)
    when forms || Option.is_none input_requests ->
    (match client.era, catalog_authority with
     | Modern, Bound (Some _) ->
       Ok (Tool_continuation
             { client; name; arguments; catalog_authority; request_state; input_requests
             ; consumed = Atomic.make false; deadline })
     | Modern, (Unbound | Bound None) -> Error (malformed "the original tool schema was not observed")
     | Legacy, (Unbound | Bound _) -> Error error)
  | Error (Transport _ | Unsent _ | Unsendable _ | Unauthorized _ | Http _ | Rpc _ | Input_required _
          | Tool_schema_changed | Tool_not_in_catalog | Before_tool_call _ | Malformed _ as error) -> Error error

let start ~forms ~post ~catalog_authority client ~name ~arguments =
  let deadline = operation_deadline post in
  let offered = ref None in
  let observe_tool (tool : tool) =
    offered := Some { input_schema = tool.input_schema; read_only = tool.read_only }
  in
  let result = call_tool_internal ~post ~deadline ~catalog_authority ~forms ~claim_send:(fun () -> true)
      ~request_state:None ~refresh_catalog:false ~observe_tool client ~name ~arguments in
  let authority = match !offered with
    | Some binding -> Bound (Some binding)
    | None -> catalog_authority
  in
  next_step ~forms ~deadline ~client ~name ~arguments ~catalog_authority:authority result

let resume ~post ~forms ~input_responses continuation =
  if Atomic.get continuation.consumed then Error Continuation_consumed
  else
    let claim_rejected = ref false in
    let claim_send () =
      if Atomic.compare_and_set continuation.consumed false true then true
      else (claim_rejected := true; false)
    in
    let result =
      call_tool_internal ~post ~deadline:continuation.deadline
        ~catalog_authority:continuation.catalog_authority
        ~claim_send ~forms ?input_responses ~request_state:continuation.request_state
        ~refresh_catalog:true ~observe_tool:(fun _ -> ())
        continuation.client ~name:continuation.name ~arguments:continuation.arguments
    in
    if !claim_rejected then Error Continuation_consumed
    else
      result
      |> next_step ~forms ~deadline:continuation.deadline
           ~client:continuation.client ~name:continuation.name
           ~arguments:continuation.arguments ~catalog_authority:continuation.catalog_authority
      |> Result.map_error (fun error -> Continuation_failed error)

let start_tool_with_continuation ~post ?(catalog_authority = Unbound) client ~name ~arguments =
  start ~post ~forms:false ~catalog_authority client ~name ~arguments

let resume_tool_with_state ~post continuation =
  resume ~post ~forms:false ~input_responses:None continuation

type interactive_error =
  | Initial_failure of error
  | Interrupted of Mcp_client_input.stop

(* No post-input failure can prove that the original call never happened.
   In particular a 401 while refreshing the catalog is not an invitation
   to refresh the token and start over. *)
let call_tool_interactive ~post ~catalog_authority ~(handler : Mcp_client_input.handler)
    client ~name ~arguments =
  let module Input = Mcp_client_input in
  let available deadline =
    if Monotonic_deadline.passed deadline then Error Input.Expired
    else if not (handler.current ()) then Error Input.Superseded
    else if Monotonic_deadline.passed deadline then Error Input.Expired
    else Ok ()
  in
  (* Every catalog page and the final send have their own last check.
     [current] may itself yield while reading the host's authority. *)
  let stopped = ref Input.Continuation_failed in
  let send ~deadline ~url ~headers ~body =
    match available deadline with
    | Ok () -> post.send ~deadline ~url ~headers ~body
    | Error reason ->
      stopped := reason;
      (match reason with
       | Input.Expired -> Error (Unsent "MCP operation deadline expired" : send_error)
       | Superseded | Unanswered | Unsupported | Schema_changed | Tool_removed | Continuation_failed ->
         Error (Unsendable "the selected connection changed" : send_error))
  in
  let post = { post with send } in
  let rec advance = function
    | Tool_completed result -> Ok result
    | Tool_continuation pending ->
      let deadline = pending.deadline in
      let* () = available deadline in
      let* input = Input.prepare pending.input_requests in
      let* reply = handler.ask ~deadline (Input.prompt input) in
      let* input_responses = Input.responses input reply in
      let* () = available deadline in
      (match resume ~post ~forms:true ~input_responses pending with
       | Ok step -> advance step
       | Error (Continuation_failed (Before_tool_call ((Tool_schema_changed | Tool_not_in_catalog) as drift))) ->
         (* The fresh catalog can be published only for the original owner.
            There was no final call on which to run the send guard. *)
         let* () = available deadline in
         Error (if drift = Tool_schema_changed then Input.Schema_changed else Input.Tool_removed)
       | Error (Continuation_consumed
               | Continuation_failed (Transport _ | Unsent _ | Unsendable _ | Unauthorized _
                 | Http _ | Rpc _ | Input_required _ | Malformed _ | Tool_schema_changed | Tool_not_in_catalog
                 | Before_tool_call (Transport _ | Unsent _ | Unsendable _ | Unauthorized _
                   | Http _ | Rpc _ | Input_required _ | Malformed _ | Before_tool_call _))) ->
         Error (if Monotonic_deadline.passed deadline then Input.Expired else !stopped))
  in
  match start ~post ~forms:true ~catalog_authority client ~name ~arguments with
  | Error error -> Error (Initial_failure error)
  | Ok step -> Result.map_error (fun reason -> Interrupted reason) (advance step)
