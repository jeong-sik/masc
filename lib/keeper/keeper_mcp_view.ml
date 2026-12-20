type schema_check = Undeclared | Validated | Unchecked
type kind = Text | Resource | Resource_link | Structured | Media | Omitted
type span = { kind : kind; start : int; bytes : int }
type t = {
  schema_check : schema_check;
  app_resource : string option;
  digest : string;
  spans : span list;
  has_omissions : bool;
  mask_only : bool;
}

let failure_warning = "The service may have applied an effect; check its state before retrying."
let failure_suffix = "\n" ^ failure_warning
let warn text = text ^ failure_suffix

let structured_prefix = "structuredContent: "

(* The line that describes a resource block of an answer starts with where
   the block came from and goes on with its description. An attached
   service's answer is MCP's, and [reference_prefix] is what the view reads a
   resource line by. A producer that carries bytes under the same shape names
   itself instead, and its line is not read by that prefix. *)
let resource_reference_prefix source = source ^ " resource reference: "
let reference_prefix = resource_reference_prefix "MCP"
let mime = "application/vnd.masc.mcp-view+json"
let mask_only t = t.mask_only
let has_shared_output t =
  not t.mask_only && List.exists (fun span ->
    match span.kind with Structured | Resource | Resource_link | Media -> true | Text | Omitted -> false) t.spans
let has_declaration t = t.schema_check <> Undeclared || Option.is_some t.app_resource
let digest text = Agent_core_sha256.(to_hex (digest_string text))
let summary ~sha256 view =
  let schema_check = Option.fold ~none:Undeclared ~some:(fun v -> v.schema_check) view in
  {schema_check; app_resource=None; digest=sha256; spans=[]; has_omissions=true; mask_only=false}

let stored ~marker t =
  {t with digest=digest marker; spans=[]; has_omissions=false; mask_only=false}

let kind_name = function
  | Text -> "text" | Resource -> "resource" | Resource_link -> "resource_link"
  | Structured -> "structured" | Media -> "media" | Omitted -> "omitted"
let check_name = function
  | Undeclared -> "undeclared" | Validated -> "validated" | Unchecked -> "unchecked"

let to_json t =
  let span s = `List [`String (kind_name s.kind); `Int s.start; `Int s.bytes] in
  `Assoc (["version", `Int 1; "schema_check", `String (check_name t.schema_check);
           "content_digest", `String t.digest; "parts", `List (List.map span t.spans)]
          @ (if t.mask_only then ["mask_only", `Bool true] else [])
          @ (if t.has_omissions then ["omitted", `Bool true] else [])
          @ match t.app_resource with None -> [] | Some uri -> ["app_resource", `String uri])

(* The same limit applies to the enclosing response. Fall back to metadata
   if a large number of small content blocks would crowd out the text. *)
let fits t = String.length (Yojson.Safe.to_string (to_json t)) < Common.max_tool_result_wire_bytes

let of_json json =
  let ( let* ) = Option.bind in
  let rec parse stop acc = function
    | [] -> Some (List.rev acc)
    | `List [`String tag; `Int start; `Int bytes] :: rest
      when start >= stop && bytes >= 0 && bytes < max_int - start ->
        let* kind = List.find_opt (fun kind -> kind_name kind = tag)
          [Text; Resource; Resource_link; Structured; Media] in
        parse (start + bytes + 1) ({kind;start;bytes}::acc) rest
    | _ -> None in
  let* fields = match json with `Assoc fields -> Some fields | _ -> None in
  let field key = List.assoc_opt key fields in
  let* schema_check = List.find_opt (fun state -> field "schema_check" = Some (`String (check_name state)))
      [Undeclared; Validated; Unchecked] in
  let* digest = match field "content_digest" with
    | Some (`String s) when String.length s = 64
          && String.for_all (function '0'..'9' | 'a'..'f' -> true | _ -> false) s -> Some s
    | _ -> None in
  let* spans = match field "parts" with Some (`List values) -> parse 0 [] values | _ -> None in
  let* app_resource = match field "app_resource" with
    | None -> Some None
    | Some uri ->
        let* output = Mcp_output_contract.of_tool
            (`Assoc ["_meta", `Assoc ["ui", `Assoc ["resourceUri", uri]]]) in
        Some output.app_resource in
  let has_omissions = field "omitted" = Some (`Bool true) in
  let mask_only = field "mask_only" = Some (`Bool true) in
  let t = {schema_check; app_resource; digest; spans; has_omissions; mask_only} in
  if fits t && Yojson.Safe.equal json (to_json t) then Some t else None

let for_result ~recorded ~redacted t =
  let size = String.length recorded in
  if not (String.equal (digest recorded) t.digest)
     || List.exists (fun s -> s.start > size || s.bytes > size - s.start) t.spans
  then None
  else if String.equal recorded redacted then Some t
  else
    let spans = match t.spans with
      | [({start=0; bytes; _} as only)] when bytes = size ->
          [{only with bytes=String.length redacted}]
      | _ -> [] in
    Some {t with digest=digest redacted; spans}

(* How deeply the brackets of a text nest outside its strings, read as JSON
   reads them. [None] when a [/] stands outside a string: JSON has none
   there, and Yojson would take it for a comment, whose words are no part of
   a value. One pass, no stack. *)
let text_nesting text =
  let length = String.length text in
  let rec outside index depth deepest =
    if index >= length
    then Some deepest
    else (
      match text.[index] with
      | '[' | '{' -> outside (index + 1) (depth + 1) (max deepest (depth + 1))
      | ']' | '}' -> outside (index + 1) (depth - 1) deepest
      | '"' -> inside (index + 1) depth deepest
      | '/' -> None
      | _ -> outside (index + 1) depth deepest)
  and inside index depth deepest =
    if index >= length
    then Some deepest
    else (
      match text.[index] with
      | '"' -> outside (index + 1) depth deepest
      | '\\' -> inside (index + 2) depth deepest
      | _ -> inside (index + 1) depth deepest)
  in
  outside 0 0 0

let redact_value ?(plain=Observability_redact.redact_text) text =
  match Yojson.Safe.from_string text with
  | json ->
      let safe = Observability_redact.redact_json_value json in
      if Yojson.Safe.equal safe json && Option.is_some (text_nesting text)
      then text else Yojson.Safe.to_string safe
  | exception Yojson.Json_error _ -> plain text
  | exception Stack_overflow -> "[REDACTED]"

let after prefix text =
    if String.starts_with ~prefix text then
      let n = String.length prefix in
      prefix ^ redact_value (String.sub text n (String.length text - n))
    else redact_value text

let safe_piece kind text = match kind with
  | Structured -> after structured_prefix text
  | Resource_link -> after reference_prefix text
  | Resource | Media ->
      (match String.index_opt text '\n' with
       | Some i -> after reference_prefix (String.sub text 0 i) ^ "\n"
            ^ redact_value (String.sub text (i+1) (String.length text - i - 1))
       | None -> redact_value text)
  | Text | Omitted -> redact_value text

let redact ~recorded view =
  (* Pre-index receipts and failure warnings also embed complete JSON on
     individual lines. Only remove data here, never infer a presentation. *)
  let whole text =
    let line text =
      if String.starts_with ~prefix:structured_prefix text then after structured_prefix text
      else if String.starts_with ~prefix:reference_prefix text then after reference_prefix text
      else
        let trimmed = String.trim text in
        if trimmed <> "" && (trimmed.[0] = '{' || trimmed.[0] = '[')
        then redact_value text else text in
    let plain body =
      String.split_on_char '\n' body |> List.map line |> String.concat "\n"
      |> Observability_redact.redact_text in
    (* The trailing warning belongs to the host. Several text blocks can
       form one JSON value before that warning is appended. *)
    if String.ends_with ~suffix:failure_suffix text then
      let n = String.length text - String.length failure_suffix in
      warn (redact_value ~plain (String.sub text 0 n))
    else redact_value ~plain text in
  match Option.bind view (for_result ~recorded ~redacted:recorded) with
  | None when Option.fold ~none:false ~some:mask_only view -> "[REDACTED]", None
  | None -> whole recorded, None
  | Some t ->
      let out = Buffer.create (String.length recorded) in
      let copy (stop,spans) span =
        if t.has_omissions && span.start > stop + (if stop = 0 then 0 else 1) then (
          if stop > 0 then Buffer.add_char out '\n';
          Buffer.add_string out "[REDACTED]\n")
        else Buffer.add_substring out recorded stop (span.start - stop);
        let text = String.sub recorded span.start span.bytes in
        let safe = safe_piece span.kind text in
        let start = Buffer.length out in
        Buffer.add_string out safe;
        span.start + span.bytes, {kind=span.kind; start; bytes=String.length safe}::spans in
      let stop,spans = List.fold_left copy (0,[]) t.spans in
      if t.has_omissions && stop < String.length recorded then (
        if stop > 0 then Buffer.add_char out '\n';
        Buffer.add_string out "[REDACTED]")
      else Buffer.add_substring out recorded stop (String.length recorded - stop);
      let combined = Buffer.contents out in
      let redacted = whole combined in
      let layout = {t with digest=digest combined; spans=List.rev spans} in
      redacted, (if t.mask_only then None else for_result ~recorded:combined ~redacted layout)

let observed_text ~recorded = function
  | None -> recorded
  | Some _ as view -> fst (redact ~recorded view)

(* Only the transport has a metadata budget. Coalesce consecutive public
   spans that need no local edits, retaining skipped regions and JSON that
   does need redaction. A compact mask cannot authorize a renderer. *)
let bounded content t =
  let t = if fits t then t else {t with app_resource=None} in
  if fits t then t
  else
    let compact (merge, acc) span =
      let piece = String.sub content span.start span.bytes in
      let same = String.equal piece (safe_piece span.kind piece) in
      match acc with
      | prev :: tail when merge && same && prev.start + prev.bytes + 1 = span.start ->
          true, {kind=Text; start=prev.start; bytes=span.start + span.bytes - prev.start} :: tail
      | _ -> same, span::acc in
    let _, reversed = List.fold_left compact (false, []) t.spans in
    let mask = {t with spans=List.rev reversed; mask_only=true} in
    let plain = {mask with spans=[]; has_omissions=false} in
    let safe = observed_text ~recorded:content (Some t) in
    let equivalent index = String.equal safe (observed_text ~recorded:content (Some index)) in
    if equivalent plain then plain
    else if fits mask && equivalent mask then mask
    else {plain with has_omissions=true}

let failure_mask ~content t =
  let message = warn content in
  let tail = {kind=Text; start=String.length content + 1; bytes=String.length failure_warning} in
  let mask = {schema_check=Undeclared; app_resource=None; digest=digest message;
              spans=t.spans @ [tail]; has_omissions=t.has_omissions; mask_only=true} in
  bounded message mask

let compose ~schema_check ~(contract : Mcp_output_contract.t) pieces =
  let content = String.concat "\n" (List.map snd pieces) in
  let _, spans = List.fold_left (fun (start,acc) (kind,text) ->
      let bytes = String.length text in
      let kept = if kind = Omitted then acc else {kind;start;bytes}::acc in
      start + bytes + 1, kept) (0,[]) pieces in
  let has_omissions = List.exists (fun (kind,_) -> kind = Omitted) pieces in
  let t = {schema_check; app_resource=contract.app_resource; has_omissions; mask_only=false;
           digest=digest content; spans=List.rev spans} in
  content, bounded content t
