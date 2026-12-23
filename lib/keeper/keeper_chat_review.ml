type destination = Public of string | Private

type block =
  | Link of { destination : destination; title : string; description : string option }
  | Image of { destination : destination; caption : string option }
  | Audio of { message_text : string }

type part =
  | Block of block
  | Layout of Yojson.Safe.t
  | Embed of
      { link : destination option
      ; image : destination option
      ; title : string
      ; description : string option
      ; fields : (string * string) list
      }
  | File of
      { name : string option
      ; title : string option
      ; media_type : string
      ; bytes : int
      ; stand_in : block option
      }
  | Unavailable

let private_path =
  Re.no_case (Re.alt (List.map Re.str
    [ Attachment_store.url_prefix; Voice_bridge_core.voice_audio_path_prefix
    ; Media_ref_scan.media_path_prefix ]))

let private_paths = Re.compile private_path

let links =
  let open Re in
  let scheme = no_case (alt (List.map str [ "https://"; "http://"; "attachment://"; "file://" ])) in
  (* Leave Slack's |label> outside the URL, including for a hidden resource. *)
  compile (seq [ alt [ scheme; private_path ]; rep (compl [ space; set ">|\"" ]) ])

(* The parser decodes query names before classification. Keep redaction markers
   readable, including when a block description is projected a second time. *)
let pct_encoder = Uri.pct_encoder ~query_value:(`Custom (`Query_value, "[]", "")) ()

let destination raw =
  let uri = Uri.of_string raw in
  match Uri.scheme uri, Uri.host uri with
  | Some ("https" | "http"), Some host
    when host <> "" && not (Re.execp private_paths (Uri.pct_decode (Uri.path uri))) ->
    let parameter (name, values) =
      if values <> [] && Secret_patterns.is_sensitive_config_key name
      then name, [ "[REDACTED]" ]
      else name, values
    in
    let uri = Uri.with_userinfo uri None in
    let uri = Uri.with_query uri (List.map parameter (Uri.query uri)) in
    Public (Uri.to_string ~pct_encoder uri
            |> Secret_patterns.redact_url_query_secrets
            |> Observability_redact.redact_text)
  | _ -> Private

let display = function Public url -> url | Private -> "[link]"
let map_destination f = function Public url -> Public (f url) | Private -> Private

let map_block f = function
  | Link { destination; title; description } ->
    Link { destination = map_destination f destination
         ; title = f title; description = Option.map f description }
  | Image { destination; caption } ->
    Image { destination = map_destination f destination; caption = Option.map f caption }
  | Audio { message_text } -> Audio { message_text = f message_text }

let hide_refs refs =
  let expanded =
    List.concat_map (fun value ->
      let value = String.trim value in
      match Media_ref_scan.parse_attachment_reference value with
      | Some reference -> [ value; Media_ref_scan.reference_sha256 reference ]
      | None when value = "" -> []
      | None when Re.execp links value ->
        (* The same private URL can occur verbatim in text and already
           stripped of credentials in a structured destination. *)
        (match destination value with Public url -> [ value; url ] | Private -> [ value ])
      | None -> [ value ]) refs
  in
  match List.sort_uniq String.compare expanded with
  | [] -> Fun.id
  | refs ->
    let pattern = Re.compile (Re.longest (Re.alt (List.map Re.str refs))) in
    Re.replace_string pattern ~by:"[private]"

let attachment =
  Re.compile (Re.seq [ Re.str Attachment_store.id_prefix; Re.rep1 Re.xdigit ])

let hide_id matched =
  let value = Re.Group.get matched 0 in
  match Media_ref_scan.parse_attachment_reference value with
  | Some _ -> "[file]"
  | None -> value

let text value =
  let media = hide_refs (Media_ref_scan.extract_bare_media_digests value) in
  value
  |> Re.replace links ~f:(fun group -> display (destination (Re.Group.get group 0)))
  |> Re.replace attachment ~f:hide_id
  |> media
  |> Observability_redact.redact_text

let given key value = Option.map (fun value -> key, `String value) value
let fields values = List.filter_map Fun.id values

let block = function
  | Link { destination; title; description } ->
    `Assoc ([ "type", `String "link"; "url", `String (display destination); "title", `String title ]
            @ fields [ given "description" description ])
  | Image { destination; caption } ->
    `Assoc ([ "type", `String "image"; "url", `String (display destination) ]
            @ fields [ given "caption" caption ])
  | Audio { message_text } -> `Assoc [ "type", `String "audio"; "description", `String message_text ]

let display_name name =
  let name = Filename.basename (String.map (function '\\' -> '/' | c -> c) (text name)) in
  match Media_ref_scan.parse_media_reference (Filename.remove_extension name) with
  | Some _ -> "[file]"
  | None -> name

let part ~redact = function
  | Block value -> block (map_block redact value)
  | Layout value -> Secret_patterns.redact_json_with ~on_string:redact value
  | Embed { link; image; title; description; fields = values } ->
    let kind = match Option.is_some link, Option.is_some image with
      | false, false -> "embed"
      | false, true -> "image"
      | true, false -> "link"
      | true, true -> "link_with_image"
    in
    let entries =
      List.map (fun (name, value) ->
        let value =
          if Secret_patterns.is_sensitive_key name then "[REDACTED]" else redact value
        in
        `Assoc [ "name", `String (redact name); "text", `String value ]) values
    in
    `Assoc ([ "type", `String kind; "title", `String (redact title) ]
            @ fields [ given "url" (Option.map (fun destination -> redact (display destination)) link)
                     ; given "image" (Option.map (fun destination -> redact (display destination)) image)
                     ; given "description" (Option.map redact description) ]
            @ if entries = [] then [] else [ "fields", `List entries ])
  | File { name; title; media_type; bytes; stand_in } ->
    `Assoc ([ "type", `String "file"; "media_type", `String (text media_type); "bytes", `Int bytes ]
            @ fields
                [ given "file" (Option.map display_name name)
                ; given "title" (Option.map redact title)
                ; Option.map (fun value -> "shown_if_not_uploaded", block (map_block redact value)) stand_in
                ])
  | Unavailable -> `Assoc [ "type", `String "file_unavailable" ]

let draft ~private_refs ~text:body ~parts =
  let hide = hide_refs private_refs in
  let redact value = text (hide value) in
  let parts = List.map (fun value -> Yojson.Safe.to_string (part ~redact value)) parts in
  String.concat "\n" (if body = "" then parts else redact body :: parts)
