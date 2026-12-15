type schema_check = Undeclared | Validated | Unchecked
type kind = Text | Resource | Resource_link | Structured | Media | Omitted
type span = { kind : kind; start : int; bytes : int }
type t = {
  schema_check : schema_check;
  app_resource : string option;
  digest : string;
  spans : span list;
}

let mime = "application/vnd.masc.mcp-view+json"
let has_declaration t = t.schema_check <> Undeclared || Option.is_some t.app_resource
let digest text = Agent_core_sha256.(to_hex (digest_string text))
let kind_name = function
  | Text -> "text" | Resource -> "resource" | Resource_link -> "resource_link"
  | Structured -> "structured" | Media -> "media" | Omitted -> "omitted"
let check_name = function
  | Undeclared -> "undeclared" | Validated -> "validated" | Unchecked -> "unchecked"

let to_json t =
  let span s = `List [`String (kind_name s.kind); `Int s.start; `Int s.bytes] in
  `Assoc (["version", `Int 1; "schema_check", `String (check_name t.schema_check);
           "content_digest", `String t.digest; "parts", `List (List.map span t.spans)]
          @ match t.app_resource with None -> [] | Some uri -> ["app_resource", `String uri])

(* The same limit applies to the enclosing response. Fall back to metadata
   if a large number of small content blocks would crowd out the text. *)
let fits t = String.length (Yojson.Safe.to_string (to_json t)) < Common.max_tool_result_wire_bytes

let compose ~schema_check ~(contract : Mcp_output_contract.t) pieces =
  let content = String.concat "\n" (List.map snd pieces) in
  let _, spans = List.fold_left (fun (start,acc) (kind,text) ->
      let bytes = String.length text in
      let kept = if kind = Omitted then acc else {kind;start;bytes}::acc in
      start + bytes + 1, kept) (0,[]) pieces in
  let t = {schema_check; app_resource=contract.app_resource;
           digest=digest content; spans=List.rev spans} in
  let t = if fits t then t else {t with spans=[]} in
  content, (if fits t then t else {t with app_resource=None})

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
  let t = {schema_check; app_resource; digest; spans} in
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
