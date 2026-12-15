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
let reference s =
  s <> "" && Lane_webhook_http.valid_escapes s
  && String.for_all (function
      | 'a'..'z' | 'A'..'Z' | '0'..'9' | '-' | '.' | '_' | '~' | ':' | '/' | '?' | '#'
      | '[' | ']' | '@' | '!' | '$' | '&' | '\'' | '(' | ')' | '*' | '+' | ',' | ';' | '=' | '%' -> true
      | _ -> false) s
  && (match String.split_on_char '#' s with [_] | [_;_] -> true | _ -> false)

let valid_mime raw =
  let token s = s <> "" && String.for_all (function
    | 'a'..'z' | '0'..'9' | '!' | '#' | '$' | '&' | '^' | '_' | '.' | '+' | '-' -> true
    | _ -> false) s in
  match String.split_on_char '/' (Lane_webhook_http.media_type raw) with
  | [a;b] -> token a && token b && valid_text raw
  | _ -> false

let required fields name =
  match List.assoc_opt name fields with
  | Some (`String s) when s <> "" && valid_text s -> Ok s
  | _ -> invalid

let valid_attribute (name, value) =
  name <> "" && String.for_all (function 'a'..'z' | '0'..'9' -> true | _ -> false) name
  && match name, value with
  | ("data" | "data_base64"), _ -> false
  | "datacontenttype", `String s -> valid_mime s
  | "dataschema", `String s -> reference s && Option.is_some (Uri.scheme (Uri.of_string s))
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
        Time_codec.parse_rfc3339 ~strict:false s |> Result.map Option.some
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
  let* event = Lane_webhook_http.parse_body body in
  match event with
  | `Assoc fields ->
      let* () = match List.assoc_opt "data_base64" fields with
        | None -> Ok ()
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
  let mime = match List.assoc_opt "datacontenttype" t.attributes with
    | Some (`String raw) -> Lane_webhook_http.media_type raw
    | _ -> "" in
  let+ data =
    if body = "" then Ok []
    else if mime = "application/json" || String.ends_with ~suffix:"+json" mime
    then Result.map (fun v -> ["data", v]) (Lane_webhook_http.parse_body body)
    else if String.starts_with ~prefix:"text/" mime && String.is_valid_utf_8 body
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
    | "content-type" when content_type = None && valid_mime value -> Ok (Some value, attrs)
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
    let* t, event = structured body in
    (* A structured sender may repeat attributes as headers. Never let
       unsigned headers introduce or replace any signed attribute. *)
    let+ () = guard (List.for_all (fun (k,v) -> List.assoc_opt k t.attributes = Some v) attrs) in
    t, event)
  else if not allow_binary || String.starts_with ~prefix:"application/cloudevents" mime then invalid
  else
    let attrs = match content_type with
      | None -> attrs | Some mime -> ("datacontenttype", `String mime)::attrs in
    let* t = context Binary attrs in
    let+ event = binary_data t body in
    t, event
