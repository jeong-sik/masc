(* https://github.com/cloudevents/spec/tree/v1.0.2/cloudevents *)
open Result.Syntax

type mode = Structured | Binary
type t = {
  mode : mode;
  attributes : (string * Yojson.Safe.t) list;
  source : string;
  id : string;
  event_type : string;
  occurred_at : float option;
}

let mode t = t.mode
let source t = t.source
let id t = t.id
let event_type t = t.event_type
let occurred_at t = t.occurred_at
let delivery_id t =
  let key = Yojson.Safe.to_string (`List [`String t.source; `String t.id]) in
  "cloudevent:" ^ Digestif.SHA256.(to_hex (digest_string key))

let invalid = Error "invalid CloudEvents context"
let guard condition = if condition then Ok () else invalid

let valid_text s =
  let rec loop i =
    if i = String.length s then true
    else
      let d = String.get_utf_8_uchar s i in
      let u = Uchar.to_int (Uchar.utf_decode_uchar d) in
      Uchar.utf_decode_is_valid d && u > 31 && (u < 127 || u > 159)
      && u land 0xffff < 0xfffe && (u < 0xfdd0 || u > 0xfdef)
      && loop (i + Uchar.utf_decode_length d) in
  loop 0

(* Source is a URI-reference. Keep its exact spelling in the identity,
   including relative paths, escaping, case and trailing slashes. *)
let uri_parts =
  let unreserved = "[a-zA-Z0-9._~!$&'()*+,;=%-]" in
  let authority = "(?:(?:" ^ unreserved ^ "|:)*@)?(?:" ^ unreserved
      ^ "*|\\[([a-zA-Z0-9:.]+)\\])(?::[0-9]*)?" in
  let path = "(?:" ^ unreserved ^ "|[:@])*" in
  let suffix = "(?:" ^ unreserved ^ "|[:@/?])*" in
  Re.Perl.compile_pat ("\\A(?:([a-zA-Z][a-zA-Z0-9+.\\-]*):)?(?://(" ^ authority ^ "))?("
    ^ path ^ "(?:/" ^ path ^ ")*)(?:\\?" ^ suffix ^ ")?(?:#" ^ suffix ^ ")?\\z")

let reference ?(absolute=false) s =
  match Re.exec_opt uri_parts s with
  | None -> false
  | Some parts ->
      let scheme = Re.Group.test parts 1 and authority = Re.Group.test parts 2 in
      let path = Re.Group.get parts 4 in
      let head = match String.index_opt path '/' with Some i -> String.sub path 0 i | None -> path in
      let valid_host = match Re.Group.get_opt parts 3 with
        | None -> true
        | Some host ->
            String.contains host ':' &&
            (try ignore (Unix.inet_addr_of_string host); true with Failure _ -> false) in
      s <> "" && Lane_webhook_http.valid_escapes s && valid_host
      && (not absolute || scheme)
      && (if authority then path = "" || path.[0] = '/'
          else not (String.starts_with ~prefix:"//" path))
      && (scheme || authority || not (String.contains head ':'))

let token = "[a-zA-Z0-9!#$%&'*+.^_`|~-]+"
let mime_name = Re.Perl.compile_pat ("\\A" ^ token ^ "/" ^ token ^ "\\z")
let parameter = Re.Perl.compile_pat
    ("; *(" ^ token ^ ") *= *(" ^ token ^ {||"(?:[^"\\]|\\.)*") *|})

(* [None] means an invalid declaration. Binary mode need not interpret
   text in a charset the host does not decode. *)
let media raw =
  let name = Lane_webhook_http.media_type raw in
  let rec attributes i seen utf8 =
    if i = String.length raw then Some (name, utf8)
    else match Re.exec_opt ~pos:i parameter raw with
      | Some m when Re.Group.start m 0 = i ->
          let key = Re.Group.get m 1 |> String.lowercase_ascii in
          let value = Re.Group.get m 2 |> String.lowercase_ascii in
          if List.mem key seen then None
          else
            let supported = key <> "charset" || List.mem value ["utf-8"; "\"utf-8\""] in
            attributes (Re.Group.stop m 0) (key::seen) (utf8 && supported)
      | Some _ | None -> None in
  if not (valid_text raw && Re.execp mime_name name) then None
  else match String.index_opt raw ';' with
    | None -> Some (name,true)
    | Some i -> attributes i [] true

let is_json name = String.ends_with ~suffix:"/json" name || String.ends_with ~suffix:"+json" name

(* Yojson accepts comments. A slash outside a string is never part of
   JSON. Reject literal control bytes and let the shared parser check
   numbers, UTF-8 and duplicate members. *)
let json text =
  let rec scan quoted i =
    if i >= String.length text then true
    else match text.[i] with
      | '\\' when quoted -> scan true (i+2)
      | '"' -> scan (not quoted) (i+1)
      | '/' when not quoted -> false
      | '\000'..'\031' when quoted -> false
      | _ -> scan quoted (i+1) in
  if scan false 0 then Lane_webhook_http.parse_body text else Error "invalid CloudEvents JSON"

let required fields name =
  match List.assoc_opt name fields with
  | Some (`String s) when s <> "" && valid_text s -> Ok s
  | _ -> invalid

let valid_attribute (name, value) =
  name <> "" && String.for_all (function 'a'..'z' | '0'..'9' -> true | _ -> false) name
  && match name, value with
  | ("data" | "data_base64"), _ -> false
  | "datacontenttype", `String s -> Option.is_some (media s)
  | "dataschema", `String s -> reference ~absolute:true s
  | "subject", `String s -> s <> "" && valid_text s
  | ("datacontenttype" | "dataschema" | "subject"), _ -> false
  | _, `String s -> valid_text s
  | _, `Bool _ -> true
  | _, `Int i -> i >= -2147483648 && i <= 2147483647
  | _ -> false

let context mode attributes =
  let* () = Lane_addon_json.unique attributes in
  let attributes = List.filter (fun (_, v) -> v <> `Null) attributes
      |> List.sort (fun (x,_) (y,_) -> String.compare x y) in
  let* () = guard (List.for_all valid_attribute attributes) in
  let* version = required attributes "specversion" in
  let* source = required attributes "source" in
  let* id = required attributes "id" in
  let* event_type = required attributes "type" in
  let* () = guard (version = "1.0" && reference source) in
  let+ occurred_at = match List.assoc_opt "time" attributes with
    | None -> Ok None
    | Some (`String s) when String.length s > 10 && (s.[10] = 'T' || s.[10] = 't') ->
        Time_codec.parse_rfc3339 ~strict:true (String.uppercase_ascii s) |> Result.map Option.some
        |> Result.map_error (fun _ -> "invalid CloudEvents time")
    | Some _ -> invalid in
  {mode; attributes; source; id; event_type; occurred_at}

let storage t =
  let tag = match t.mode with Structured -> "structured" | Binary -> "binary" in
  Yojson.Safe.to_string (`List [`String tag; `Assoc t.attributes])

let restore bytes =
  let* value = Lane_webhook_http.parse_body bytes in
  let* t = match value with
    | `List [`String "structured"; `Assoc fields] -> context Structured fields
    | `List [`String "binary"; `Assoc fields] -> context Binary fields
    | _ -> invalid in
  if storage t = bytes then Ok t else invalid

let structured body =
  let* event = json body in
  match event with
  | `Assoc fields ->
      let* () = match List.assoc_opt "data_base64" fields with
        | None ->
            (match List.assoc_opt "datacontenttype" fields, List.assoc_opt "data" fields with
             | Some (`String raw), Some v when not (is_json (Lane_webhook_http.media_type raw)) ->
                 guard (match v with `String _ -> true | _ -> false)
             | _ -> Ok ())
        | Some (`String b64) when not (List.mem_assoc "data" fields) ->
            (match Base64.decode b64 with
             | Ok bytes -> guard (Base64.encode_string bytes = b64)
             | Error _ -> invalid)
        | _ -> invalid in
      let+ meta = context Structured
          (List.remove_assoc "data" (List.remove_assoc "data_base64" fields)) in
      meta, event
  | _ -> invalid

let binary_data t body =
  let mime,utf8 = match List.assoc_opt "datacontenttype" t.attributes with
    | Some (`String raw) -> Option.value ~default:("",false) (media raw)
    | _ -> "",false in
  let+ data =
    if body = "" then Ok []
    else if utf8 && is_json mime
    then Result.map (fun v -> ["data", v]) (json body)
    else if utf8 && String.starts_with ~prefix:"text/" mime && String.is_valid_utf_8 body
    then Ok ["data", `String body]
    else Ok ["data_base64", `String (Base64.encode_string body)] in
  `Assoc (t.attributes @ data)

let payload t ~body =
  match t.mode with
  | Binary -> binary_data t body
  | Structured ->
      let* original, event = structured body in
      if original.attributes = t.attributes then Ok event else invalid

let decode ~allow_binary ~headers ~body =
  let collect prev (name, value) =
    let* content_type, attrs = prev in
    match String.lowercase_ascii name with
    | "content-type" when content_type = None && Option.is_some (media value) -> Ok (Some value, attrs)
    | "content-type" -> invalid
    | "content-encoding" when String.lowercase_ascii value <> "identity" -> invalid
    | key when String.starts_with ~prefix:"ce-" key ->
        let key = String.sub key 3 (String.length key - 3) in
        let* () = guard (Lane_webhook_http.valid_escapes value && key <> "datacontenttype"
          && String.for_all (fun c -> c >= '!' && c <= '~' && c <> '"') value) in
        let decoded = Uri.pct_decode value in
        let+ () = guard (valid_text decoded) in
        content_type, (key, `String decoded)::attrs
    | _ -> Ok (content_type, attrs) in
  let* content_type, attrs = List.fold_left collect (Ok (None, [])) headers in
  let* () = Lane_addon_json.unique attrs in
  let mime = Option.fold ~none:"" ~some:Lane_webhook_http.media_type content_type in
  if mime = "application/cloudevents+json" then (
    let* () = guard (Option.bind content_type media = Some (mime,true)) in
    let* t, event = structured body in
    (* A structured sender may repeat attributes as headers. Never let
       unsigned headers introduce or replace any signed attribute. *)
    let matches (key, value) =
      match List.assoc_opt key t.attributes with
      | Some (`String _ as field) -> field = value
      | Some (`Bool b) -> `String (string_of_bool b) = value
      | Some (`Int n) -> `String (string_of_int n) = value
      | _ -> false in
    let+ () = guard (List.for_all matches attrs) in
    t, event)
  else if not allow_binary || String.starts_with ~prefix:"application/cloudevents" mime then invalid
  else
    let attrs = match content_type with
      | None -> attrs | Some mime -> ("datacontenttype", `String mime)::attrs in
    let* t = context Binary attrs in
    let+ event = binary_data t body in
    t, event
