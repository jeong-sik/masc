module Input = Mcp_client_input
module Mcp = Mcp_protocol.Mcp_types
module Json = Lane_addon_json
open Result.Syntax

type form = {
  display : Yojson.Safe.t;
  schema : Yojson.Safe.t;
  formats : (string * string) list;
}

type t = State | Forms of form list

let require condition = if condition then Ok () else Error ()
let checked result = Result.map_error (fun _ -> ()) result
let fields = function
  | `Assoc fields -> let* () = checked (Json.unique fields) in Ok fields
  | _ -> Error ()
let only names obj = require (List.for_all (fun (name, _) -> List.mem name names) obj)
let text ~redact = function
  | `String s when String.is_valid_utf_8 s && String.equal s (redact s) -> Ok s
  | _ -> Error ()
let optional read = function
  | Some value -> let+ x = read value in Some x
  | None -> Ok None
let nonempty_list f = function
  | `List (_ :: _ as items) -> Masc_result_list.map f items
  | _ -> Error ()
let unique_values pairs = let* () = checked (Json.unique pairs) in Ok pairs
let option_value f = function Some value -> [f value] | None -> []
let strings = List.map (fun s -> `String s)

(* Normalize all three MCP encodings of a single select, and both
   encodings of array choices. The wire value stays distinct from its
   display label. The same choices supply the validation enum. *)
let options ~redact ~multiple ~minimum obj =
  let select_key = if multiple then "anyOf" else "oneOf" in
  let field name = List.assoc_opt name obj in
  let* () = require (not (multiple && List.mem_assoc "enumNames" obj)) in
  let string = text ~redact in
  let* pairs = match field "enum", field "enumNames", field select_key with
    | Some values, names, None ->
      let* values = nonempty_list string values in
      let* names = optional (nonempty_list string) names in
      let labels = Option.value names ~default:values in
      let* () = require (List.compare_lengths values labels = 0) in
      Ok (List.combine values labels)
    | None, None, Some variants ->
      nonempty_list (fun choice ->
        let* fields = fields choice in
        let* () = only ["const"; "title"] fields in
        match List.assoc_opt "const" fields, List.assoc_opt "title" fields with
        | Some value, Some title ->
          let* value = string value in
          let+ title = string title in value, title
        | _ -> Error ()) variants
    | _ -> Error ()
  in
  let* pairs = unique_values pairs in
  let* () = require (minimum <= List.length pairs) in
  let display = List.map (fun (value, label) ->
      `Assoc ["value", `String value; "title", `String label]) pairs in
  Ok (("options", `List display), ("enum", `List (strings (List.map fst pairs))))

let safe_number = function
  | `Int n -> n >= -9_007_199_254_740_991 && n <= 9_007_199_254_740_991
  | `Float n -> Float.is_finite n && Float.abs n <= 9_007_199_254_740_991.
  | _ -> false

let bounds ?(integer=false) ~count low high obj =
  let read value =
    let valid = if count then match value with
      | `Int n -> n >= 0 && safe_number value
      | _ -> false
    else safe_number value in
    let+ () = require valid in value
  in
  let* lower = optional read (List.assoc_opt low obj) in
  let* upper = optional read (List.assoc_opt high obj) in
  let* () = match lower, upper with
    | Some a, Some b ->
      let a = Yojson.Safe.Util.to_number a and b = Yojson.Safe.Util.to_number b in
      require (if integer then Float.ceil a <= Float.floor b else a <= b)
    | _ -> Ok () in
  Ok (option_value (fun v -> low, v) lower @ option_value (fun v -> high, v) upper)

(* Dashboard email controls collect a single, unquoted mailbox. *)
let email_local = Re.Perl.compile_pat {mail|\A[A-Za-z0-9!#$%&'*+/=?^_`{|}~\-]+(?:\.[A-Za-z0-9!#$%&'*+/=?^_`{|}~\-]+)*\z|mail}

let valid_format format value =
  let compact = String.for_all (fun ch -> ch > ' ' && ch <> '\127') value in
  match format with
  | "email" ->
    compact && (match String.split_on_char '@' value with
      | [local; domain] ->
        domain <> "" && Re.execp email_local local && not (String.ends_with ~suffix:"." domain)
        && Result.is_ok (Result.bind (Domain_name.of_string domain) Domain_name.host)
      | _ -> false)
  | "uri" -> Keeper_mcp_uri.valid value
  | "date" ->
    String.length value = 10 && Result.is_ok (Ptime.of_rfc3339 (value ^ "T00:00:00Z"))
  | "date-time" ->
    (* RFC 3339 section 5.6 permits lowercase T and Z. A numeric offset
       must still include a colon and minutes. *)
    Result.is_ok (Ptime.of_rfc3339 ~strict:true (String.uppercase_ascii value))
  | _ -> false

let feasible_length format range =
  let bound name fallback = match List.assoc_opt name range with
    | Some (`Int n) -> n
    | _ -> fallback in
  let low = bound "minLength" 0 and high = bound "maxLength" max_int in
  let fits length = low <= length && length <= high in
  match format with
  | Some "date" -> fits (String.length "2000-01-01")
  | Some "date-time" ->
    fits (String.length "2000-01-01T00:00:00Z") || high >= String.length "2000-01-01T00:00:00.0Z"
  | Some ("email" | "uri") -> high >= 3
  | None | Some _ -> true

let check_value ~redact format value =
  let scalar value = match value with
    | `Bool _ -> Ok ()
    | `String _ ->
      let* s = text ~redact value in
      (match format with None -> Ok () | Some f -> require (valid_format f s))
    | _ -> require (safe_number value) in
  match value with
  | `List values ->
    let* selected = Masc_result_list.map (text ~redact) values in
    require (List.length selected = List.length (List.sort_uniq String.compare selected))
  | _ -> scalar value

let field ~redact required (name, definition) =
  let* _ = text ~redact (`String name) in
  let safe_label key =
    let key = String.map (function ' ' -> '_' | ch -> ch) (String.trim key) in
    not (Secret_patterns.is_sensitive_key key || Secret_patterns.is_sensitive_config_key key) in
  let* () = require (String.trim name <> "" && safe_label name) in
  let* obj = fields definition in
  let get key = List.assoc_opt key obj in
  let* title = optional (text ~redact) (get "title") in
  let* description = optional (text ~redact) (get "description") in
  let* () = require (Option.fold ~none:true ~some:safe_label title) in
  let* kind = match get "type" with Some (`String kind) -> Ok kind | _ -> Error () in
  let allow extra = only ("type" :: "title" :: "description" :: "default" :: extra) obj in
  let* constraints, display, validation, format = match kind with
    | "string" when List.exists (fun k -> List.mem_assoc k obj) ["oneOf"; "enum"; "enumNames"] ->
      let* () = allow ["oneOf"; "enum"; "enumNames"] in
      let+ display, enum = options ~redact ~multiple:false ~minimum:0 obj in
      [], [display], [enum], None
    | "string" ->
      let* () = allow ["format"; "minLength"; "maxLength"] in
      let* format = match get "format" with
        | None -> Ok None
        | Some (`String (("email" | "uri" | "date" | "date-time") as f)) -> Ok (Some f)
        | Some _ -> Error () in
      let* range = bounds ~count:true "minLength" "maxLength" obj in
      let+ () = require (feasible_length format range) in
      range, option_value (fun f -> "format", `String f) format, [], format
    | "boolean" -> let+ () = allow [] in [], [], [], None
    | "number" | "integer" ->
      let* () = allow ["minimum"; "maximum"] in
      let+ range = bounds ~integer:(kind = "integer") ~count:false "minimum" "maximum" obj in range, [], [], None
    | "array" ->
      let* () = allow ["items"; "minItems"; "maxItems"] in
      let* range = bounds ~count:true "minItems" "maxItems" obj in
      let* items = match get "items" with Some raw -> fields raw | None -> Error () in
      let* () = only ["type"; "enum"; "anyOf"] items in
      let* () = match List.assoc_opt "type" items with
        | Some (`String "string") -> Ok ()
        | None when List.mem_assoc "anyOf" items -> Ok ()
        | Some _ | None -> Error () in
      let minimum = match List.assoc_opt "minItems" range with
        | Some (`Int n) -> n
        | _ -> 0 in
      let+ display, enum = options ~redact ~multiple:true ~minimum items in
      range, [display], ["items", `Assoc ["type", `String "string"; enum]], None
    | _ -> Error () in
  let common = ("type", `String kind) :: constraints in
  let schema = `Assoc (common @ validation) in
  let* default = optional (fun value ->
      let* () = check_value ~redact format value in
      checked (Lane_addon_action.validate_input ~name:"default" ~schema value)) (get "default") in
  let display = `Assoc (
     [ "name", `String name; "required", `Bool (List.mem name required) ]
     @ common @ display
     @ option_value (fun value -> "title", `String value) title
     @ option_value (fun value -> "description", `String value) description
     @ option_value (fun value -> "default", value) default) in
  Ok (display, (name, schema), Option.map (fun f -> name, f) format)

let form ~redact (input : Input.form) =
  let* message = text ~redact (`String input.message) in
  let* () = require (String.trim message <> "") in
  let* obj = fields input.requested_schema in
  let* () = only ["$schema"; "type"; "properties"; "required"; "additionalProperties"] obj in
  let* () = match List.assoc_opt "additionalProperties" obj with
    | None | Some (`Bool false) -> Ok ()
    | Some _ -> Error () in
  let* () = match List.assoc_opt "$schema" obj with
    | None | Some (`String _) -> Ok ()
    | Some _ -> Error () in
  let* properties = match List.assoc_opt "type" obj, List.assoc_opt "properties" obj with
    | Some (`String "object"), Some raw -> fields raw
    | _ -> Error () in
  let* required = match List.assoc_opt "required" obj with
    | Some (`List values) -> Masc_result_list.map (text ~redact) values
    | None -> Ok []
    | Some _ -> Error () in
  let* rows = Masc_result_list.map (field ~redact required) properties in
  let properties = List.map (fun (_, pair, _) -> pair) rows in
  let schema = `Assoc ["type", `String "object"; "properties", `Assoc properties;
    "required", `List (strings required); "additionalProperties", `Bool false] in
  let* () = checked (Lane_addon_action.validate_value_schema schema) in
  let display = `Assoc ["message", `String message;
    "fields", `List (List.map (fun (d, _, _) -> d) rows)] in
  Ok { display; schema; formats = List.filter_map (fun (_, _, f) -> f) rows }

let prepare ~redact = function
  | Input.State_only -> Ok State
  | Input.Forms [] -> Error ()
  | Input.Forms forms ->
    let+ forms = Masc_result_list.map (form ~redact) forms in Forms forms

let view = function
  | State -> `Assoc ["kind", `String "state"]
  | Forms forms -> `Assoc ["kind", `String "forms";
      "forms", `List (List.map (fun form -> form.display) forms)]

let answer_form ~redact form json =
  let* obj = fields json in
  let* () = only ["action"; "content"] obj in
  let* action = match List.assoc_opt "action" obj with
    | Some raw -> checked (Mcp.elicitation_action_of_yojson raw)
    | None -> Error () in
  match action, List.assoc_opt "content" obj with
  | (Mcp.Decline | Mcp.Cancel), None -> Ok { Mcp.action; content = None }
  | Mcp.Accept, Some (`Assoc values as content) ->
    let* () = checked (Json.unique values) in
    let* _ = Masc_result_list.map (fun (name, value) ->
        check_value ~redact (List.assoc_opt name form.formats) value) values in
    let* () = require (Tool_input_contract.bounds_comparable ~schema:form.schema content) in
    let* _ = checked (Lane_addon_action.validate_input ~schema:form.schema ~name:"form" content) in
    Ok { Mcp.action; content = Some values }
  | (Mcp.Decline | Mcp.Cancel), Some _ | Mcp.Accept, (None | Some _) -> Error ()

let answer ~redact t json =
  match t, json with
  | State, `String "resume" -> Ok Input.Resume
  | Forms forms, `List answers when List.compare_lengths forms answers = 0 ->
    let+ replies = Masc_result_list.map (fun (form, answer) -> answer_form ~redact form answer)
        (List.combine forms answers) in
    Input.Replies replies
  | (State | Forms _), _ -> Error ()
