module S = Mcp_protocol.Mcp_types
module Stdio_server = Mcp_protocol_eio.Generic_server.Make (Mcp_protocol_eio.Stdio_transport)

type source = {
  source_id : string;
  incarnation : string;
  cursor : string option;
  complete : bool;
  detail : string option;
  observations : (string * Yojson.Safe.t) list list;
  snapshot : Yojson.Safe.t option;
}

open Result.Syntax

(* An absent key reads as null, as Python's [dict.get] does. *)
let field fields key = Option.value (List.assoc_opt key fields) ~default:`Null

let object_value name = function
  | `Assoc fields -> Ok fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (name ^ " must be an object")

let nonempty name = function
  | `String value when value <> "" -> Ok value
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (name ^ " must be a nonempty string")

let optional name = function
  | `Null -> Ok None
  | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _) as value ->
    Result.map Option.some (nonempty name value)

let boolean name = function
  | `Bool value -> Ok value
  | `Assoc _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (name ^ " must be a boolean")

let number name value =
  let finite x = if Float.is_finite x then Ok x else Error (name ^ " must be a finite number") in
  match value with
  | `Float x -> finite x
  | `Int n -> finite (Float.of_int n)
  | `Intlit digits -> finite (float_of_string digits)
  | `Assoc _ | `Bool _ | `List _ | `Null | `String _ -> Error (name ^ " must be a finite number")

let rec finite = function
  | `Float x when not (Float.is_finite x) -> false
  | `Assoc fields -> List.for_all (fun (_, value) -> finite value) fields
  | `List items -> List.for_all finite items
  | `Float _ | `Bool _ | `Int _ | `Intlit _ | `Null | `String _ -> true

let evidence_item item =
  let* fields = object_value "evidence item" item in
  let* sha256 = optional "sha256" (field fields "sha256") in
  let* () = match sha256 with
    | Some digest when not (String_util.is_lowercase_sha256_hex digest) ->
      Error "sha256 must be a lowercase SHA-256 digest or null"
    | Some _ | None -> Ok () in
  let* uri = nonempty "evidence.uri" (field fields "uri") in
  Ok (`Assoc [ "uri", `String uri; "sha256", Json_encode.string_opt sha256 ])

let evidence = function
  | `List items -> Masc_result_list.map evidence_item items
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
    Error "evidence must be an array"

let sources_of_json = function
  | `List items ->
    Masc_result_list.map (fun item ->
      let* fields = object_value "source" item in
      let* observations = match field fields "observations" with
        | `List observations -> Ok observations
        | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
          Error "source.observations must be an array" in
      let* source_id = nonempty "source_id" (field fields "source_id") in
      let* incarnation = nonempty "incarnation" (field fields "incarnation") in
      let* cursor = optional "cursor" (field fields "cursor") in
      let* complete = boolean "complete" (field fields "complete") in
      let* detail = optional "detail" (field fields "detail") in
      let* observations = Masc_result_list.map (object_value "observation") observations in
      let* snapshot = match field fields "snapshot_evidence" with
        | `Null -> Ok None
        | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _) as kept ->
          Result.map Option.some (evidence_item kept) in
      Ok { source_id; incarnation; cursor; complete; detail; observations; snapshot }) items
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
    Error "sources must be an array"

let coverage ?(missing = []) source =
  let detail = match Option.to_list source.detail @ missing with
    | [] -> None
    | details -> Some (String.concat "; " details) in
  `Assoc [ "source_id", `String source.source_id; "incarnation", `String source.incarnation;
           "cursor", Json_encode.string_opt source.cursor;
           "complete", `Bool (source.complete && List.is_empty missing); "detail", Json_encode.string_opt detail ]

(* Python's [json.dumps] with [ensure_ascii]: the two-character escapes it
   names, [\u00XX] for the other control characters and DEL, and a UTF-16
   pair in lowercase hex for every character past U+007E. *)
let add_python_ascii buffer text =
  let rec go index =
    if index >= String.length text then Ok ()
    else
      let decoded = String.get_utf_8_uchar text index in
      if not (Uchar.utf_decode_is_valid decoded) then Error "an id part is not valid UTF-8"
      else begin
        (match Uchar.to_int (Uchar.utf_decode_uchar decoded) with
         | 0x22 -> Buffer.add_string buffer "\\\""
         | 0x5c -> Buffer.add_string buffer "\\\\"
         | 0x0a -> Buffer.add_string buffer "\\n"
         | 0x0d -> Buffer.add_string buffer "\\r"
         | 0x09 -> Buffer.add_string buffer "\\t"
         | 0x08 -> Buffer.add_string buffer "\\b"
         | 0x0c -> Buffer.add_string buffer "\\f"
         | code when code >= 0x20 && code <= 0x7e -> Buffer.add_char buffer (Char.chr code)
         | code when code < 0x10000 -> Printf.bprintf buffer "\\u%04x" code
         | code ->
           let offset = code - 0x10000 in
           Printf.bprintf buffer "\\u%04x\\u%04x" (0xd800 lor (offset lsr 10)) (0xdc00 lor (offset land 0x3ff)));
        go (index + Uchar.utf_decode_length decoded)
      end in
  go 0

let stable_id parts =
  let buffer = Buffer.create 128 in
  Buffer.add_char buffer '[';
  let rec add first = function
    | [] -> Ok ()
    | part :: rest ->
      if not first then Buffer.add_char buffer ',';
      Buffer.add_char buffer '"';
      let* () = add_python_ascii buffer part in
      Buffer.add_char buffer '"';
      add false rest in
  let* () = add true parts in
  Buffer.add_char buffer ']';
  Ok (Digestif.SHA256.(digest_string (Buffer.contents buffer) |> to_hex))

let source_keys = [ "source_id"; "incarnation"; "source_event_id" ]

type kind = Event | Value

let kind_name = function Event -> "event" | Value -> "value"

let row ?(kind = Event) source observation ~lane ~subject ~title ~fields =
  let* event_id = nonempty "observation.id" (field observation "id") in
  let* id = stable_id [ source.source_id; source.incarnation; event_id ] in
  let* observed_at = number "observed_at" (field observation "observed_at") in
  let* actor = optional "actor" (field observation "actor") in
  let* evidence = evidence (field observation "evidence") in
  let keys = source_keys @ List.map fst fields in
  if List.length (List.sort_uniq String.compare keys) <> List.length keys then
    Error "row fields must have distinct names other than source_id, incarnation and source_event_id"
  else
    Ok (`Assoc [
      "id", `String id; "lane_id", `String lane; "kind", `String (kind_name kind); "title", `String title;
      "observed_at", `Float observed_at; "subject_id", `String subject; "clock", `Null;
      "actor", Json_encode.string_opt actor;
      "fields", `Assoc (("source_id", `String source.source_id)
                        :: ("incarnation", `String source.incarnation)
                        :: ("source_event_id", `String event_id) :: fields);
      "evidence", `List evidence; "related_ids", `List [] ])

let typed name = `Assoc [ "type", `String name ]
let nullable_string = `Assoc [ "type", `List [ `String "string"; `String "null" ] ]
let closed properties required =
  `Assoc [ "type", `String "object"; "additionalProperties", `Bool false;
           "required", `List (List.map (fun key -> `String key) required);
           "properties", `Assoc properties ]
let array items = `Assoc [ "type", `String "array"; "items", items ]

let evidence_schema = closed [ "uri", typed "string"; "sha256", nullable_string ] [ "uri"; "sha256" ]

let row_schema =
  closed
    [ "id", typed "string"; "lane_id", typed "string"; "title", typed "string";
      "subject_id", typed "string";
      "kind", `Assoc [ "enum", `List [ `String "event"; `String "value"; `String "relation" ] ];
      "observed_at", typed "number"; "actor", nullable_string; "fields", typed "object";
      "clock", `Assoc [ "anyOf", `List [ typed "null";
        closed [ "domain", typed "string"; "value", typed "string" ] [ "domain"; "value" ] ] ];
      "evidence", array evidence_schema; "related_ids", array (typed "string") ]
    [ "id"; "lane_id"; "kind"; "title"; "observed_at"; "subject_id"; "clock"; "actor"; "fields";
      "evidence"; "related_ids" ]

let coverage_schema =
  closed
    [ "source_id", typed "string"; "incarnation", typed "string"; "cursor", nullable_string;
      "complete", typed "boolean"; "detail", nullable_string ]
    [ "source_id"; "incarnation"; "cursor"; "complete"; "detail" ]

let output_schema =
  closed [ "rows", array row_schema; "coverage", array coverage_schema ] [ "rows"; "coverage" ]

let input_schema =
  closed [ "binding", typed "object"; "sources", array (typed "object") ] [ "binding"; "sources" ]

let nonempty_text = `Assoc [ "type", `String "string"; "minLength", `Int 1 ]

let context_schema =
  closed [ "instance_id", nonempty_text; "incarnation", nonempty_text ] [ "instance_id"; "incarnation" ]

(* A package with an act port gets its context with every observation too
   (lane_addon_worker_protocol.ml). *)
let acting_input_schema =
  closed [ "context", context_schema; "binding", typed "object"; "sources", array (typed "object") ]
    [ "context"; "binding"; "sources" ]

(* The host refuses Ready unless the act tool requires exactly these three,
   as closed objects (Lane_addon_action.validate_schema). *)
let action_input_schema action =
  closed [ "context", context_schema; "request_id", nonempty_text; "action", action ]
    [ "context"; "request_id"; "action" ]

type observe =
  Mcp_protocol_eio.Handler.context -> binding:(string * Yojson.Safe.t) list -> source list -> (Yojson.Safe.t, string) result

let non_finite = "JSON data must contain only finite numbers"

(* Every refusal goes back as an error result whose text is the reason. An
   answer's text is the output itself unless [summary] stands in for it. *)
let answer ?summary arguments read =
  match arguments with
  | None | Some (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) ->
    Lane_worker_reply.text ~is_error:true "arguments must be an object"
  | Some (`Assoc fields as arguments) ->
    let answer =
      if not (finite arguments) then Error non_finite
      else
        let* output = read fields in
        if finite output then Ok output else Error non_finite in
    match answer with
    | Ok output ->
      Lane_worker_reply.text ~structured:output ~is_error:false
        (match summary with Some summary -> summary | None -> Yojson.Safe.to_string output)
    | Error reason -> Lane_worker_reply.text ~is_error:true reason

(* An exception becomes an error result that names it, so the worker keeps
   serving; cancellation still unwinds. *)
let contained ?summary ~tool read arguments =
  match answer ?summary arguments read with
  | result -> Ok result
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn -> Ok (Lane_worker_reply.text ~is_error:true (tool ^ " raised " ^ Printexc.to_string exn))

let observe_tool ~description ~input_schema ~samples : S.tool =
  { name = "lane_observe"; description = Some description; input_schema;
    output_schema = Some output_schema; title = None; icon = None; execution = None;
    annotations = Some { title = None; read_only_hint = Some (not samples);
                         destructive_hint = Some false; idempotent_hint = Some (not samples);
                         open_world_hint = Some samples } }

let server ~name ~version ~description ~samples (observe : observe) =
  Stdio_server.create ~name ~version ()
  |> Stdio_server.add_tool (observe_tool ~description ~input_schema ~samples)
    (fun context _name -> contained ~tool:"lane_observe" (fun fields ->
       let* binding = object_value "binding" (field fields "binding") in
       let* sources = sources_of_json (field fields "sources") in
       observe context ~binding sources))

type context = { instance_id : string; incarnation : string }

(* Exactly these keys: a field the host did not send is refused, not read. *)
let exact name keys fields =
  if List.sort String.compare (List.map fst fields) = List.sort String.compare keys then Ok ()
  else Error (name ^ " has missing or unexpected fields")

let context_of_json value =
  let* fields = object_value "context" value in
  let* () = exact "context" [ "instance_id"; "incarnation" ] fields in
  let* instance_id = nonempty "context.instance_id" (field fields "instance_id") in
  let* incarnation = nonempty "context.incarnation" (field fields "incarnation") in
  Ok { instance_id; incarnation }

type answer = {
  transfer : Lane_action_wire.transfer;
  result : (Yojson.Safe.t, Yojson.Safe.t) result;
  rows : Yojson.Safe.t list;
  coverage : Yojson.Safe.t list;
}

let answer_json answer =
  Lane_action_wire.worker_answer answer.transfer ~result:answer.result
    ~output:(`Assoc [ "rows", `List answer.rows; "coverage", `List answer.coverage ])

type action = {
  tool : string;
  description : string;
  input_schema : Yojson.Safe.t;
  act : context -> request_id:string -> (string * Yojson.Safe.t) list -> (answer, string) result;
}

type acting_observe =
  context -> binding:(string * Yojson.Safe.t) list -> source list -> (Yojson.Safe.t, string) result

type host_requests = {
  listing : unit -> Yojson.Safe.t list;
  deliver : request_id:string -> (string * Yojson.Safe.t) list -> (bool, string) result;
}

let no_arguments = closed [] []
let result_arguments = closed [ "request_id", nonempty_text; "result", typed "object" ] [ "request_id"; "result" ]

let plain_tool name description input_schema : S.tool =
  { name; description = Some description; input_schema; output_schema = None; title = None;
    icon = None; execution = None; annotations = None }

(* The host lists what the worker waits for and delivers one result at a time
   (Lane_addon_host_request). A listing answers once, the host's default
   One_answer mode. *)
let with_host_requests requests server =
  server
  |> Stdio_server.add_tool
    (plain_tool "lane_host_requests" "List the requests this worker waits for." no_arguments)
    (* The host reads only the structured answer, and a listing can carry
       file bytes: the text does not repeat it. *)
    (fun _context _name -> contained ~summary:"Host requests" ~tool:"lane_host_requests" (fun fields ->
       let* () = exact "lane_host_requests" [] fields in
       Ok (`Assoc [ "requests", `List (requests.listing ()) ])))
  |> Stdio_server.add_tool
    (plain_tool "lane_host_result" "Take one result the host delivers." result_arguments)
    (fun _context _name -> contained ~summary:"Host result" ~tool:"lane_host_result" (fun fields ->
       let* () = exact "lane_host_result" [ "request_id"; "result" ] fields in
       let* request_id = nonempty "request_id" (field fields "request_id") in
       let* result = object_value "result" (field fields "result") in
       let* accepted = requests.deliver ~request_id result in
       Ok (`Assoc [ "accepted", `Bool accepted ])))

let acting_server ?host_requests ~name ~version ~description (observe : acting_observe) action =
  let act_tool : S.tool =
    { name = action.tool; description = Some action.description;
      input_schema = action_input_schema action.input_schema; output_schema = None; title = None;
      icon = None; execution = None; annotations = None } in
  Stdio_server.create ~name ~version ()
  |> Stdio_server.add_tool
    (observe_tool ~description ~input_schema:acting_input_schema ~samples:false)
    (fun _context _name -> contained ~tool:"lane_observe" (fun fields ->
       let* () = exact "observation" [ "context"; "binding"; "sources" ] fields in
       let* context = context_of_json (field fields "context") in
       let* binding = object_value "binding" (field fields "binding") in
       let* sources = sources_of_json (field fields "sources") in
       observe context ~binding sources))
  |> Stdio_server.add_tool act_tool (fun _context _name -> contained ~tool:action.tool (fun fields ->
       let* () = exact action.tool [ "context"; "request_id"; "action" ] fields in
       let* context = context_of_json (field fields "context") in
       let* request_id = nonempty "request_id" (field fields "request_id") in
       let* input = object_value "action" (field fields "action") in
       let* answer = action.act context ~request_id input in
       Ok (answer_json answer)))
  |> fun server -> match host_requests with
  | None -> server
  | Some requests -> with_host_requests requests server

type server = Stdio_server.t

type host_port = {
  source_id : string;
  observed_by_host : string;
  no_binding : string;
  no_grant : string;
}

let host_port_server ~name ~version ~description ~port host_port =
  (* The declaration binds no source, so the host sends none. Input that comes
     any other way did not pass the host's authenticated ingress. *)
  let observe (context : context) ~binding sources =
    match binding, sources with
    | [ "sources", `List [] ], [] ->
      Ok (`Assoc [
        "rows", `List [];
        "coverage", `List [ `Assoc [
          "source_id", `String host_port.source_id; "incarnation", `String context.incarnation;
          "cursor", `Null; "complete", `Bool false; "detail", `String host_port.observed_by_host ] ] ])
    | _, _ -> Error host_port.no_binding in
  let send _context ~request_id _action =
    Ok { transfer = Lane_action_wire.Not_attempted;
         result = Error (`Assoc [ "request_id", `String request_id; "reason", `String host_port.no_grant ]);
         rows = []; coverage = [] } in
  acting_server ~name ~version ~description observe
    { tool = "send"; description = port;
      input_schema =
        `Assoc [ "type", `String "object"; "properties", `Assoc []; "additionalProperties", `Bool false ];
      act = send }

(* The host bounds what it sends: sources and model answers fit the
   manifest's max_reply_bytes, the binding comes from the declaration, and the
   JSON-RPC envelope comes on top. A cap here would end the worker on a line
   the host may send (the stdio transport raises past it), so the worker
   reads each line whole.

   No clock: with one, the server gives every request to the host, a
   sampling call included, 60 seconds. The host owns cancellation and keeps
   the outcome of a model call it finished, so the worker waits for it. *)
let run server ~stdin ~stdout =
  Stdio_server.run server
    ~transport:(Mcp_protocol_eio.Stdio_transport.create ~stdin ~stdout ~max_size:max_int ()) ()
