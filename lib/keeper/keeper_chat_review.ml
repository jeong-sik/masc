type block =
  | Link of { title : string; description : string option }
  | Image of { caption : string option }
  | Audio of { message_text : string }

type part =
  | Block of block
  | Embed of
      { has_link : bool
      ; has_image : bool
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

let map_block f = function
  | Link { title; description } -> Link { title = f title; description = Option.map f description }
  | Image { caption } -> Image { caption = Option.map f caption }
  | Audio { message_text } -> Audio { message_text = f message_text }

let hide_refs refs =
  let expanded =
    List.concat_map (fun value ->
      let value = String.trim value in
      match Media_ref_scan.parse_attachment_reference value with
      | Some reference -> [ value; Media_ref_scan.reference_sha256 reference ]
      | None -> if value = "" then [] else [ value ]) refs
  in
  match List.sort_uniq String.compare expanded with
  | [] -> Fun.id
  | refs ->
    let pattern = Re.compile (Re.longest (Re.alt (List.map Re.str refs))) in
    Re.replace_string pattern ~by:"[private]"

(* A Slack-labelled link can also occur in the message body. Preserve its
   label before removing bare destinations. *)
let resource =
  Re.no_case (Re.alt (List.map Re.str
    [ "https://"; "http://"; "attachment://"; "file://"; Attachment_store.url_prefix
    ; Voice_bridge_core.voice_audio_path_prefix; Media_ref_scan.media_path_prefix ]))

let labelled =
  let open Re in
  compile (seq [ char '<'; resource; rep (compl [ space; set ">|" ]); char '|' ])

let links = Re.compile (Re.seq [ resource; Re.rep (Re.compl [ Re.space ]) ])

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
  |> Re.replace_string labelled ~by:"<[link]|"
  |> Re.replace_string links ~by:"[link]"
  |> Re.replace attachment ~f:hide_id
  |> media
  |> Observability_redact.redact_text

let given key value = Option.map (fun value -> key, `String value) value
let fields values = List.filter_map Fun.id values

let block = function
  | Link { title; description } ->
    `Assoc ([ "type", `String "link"; "title", `String title ] @ fields [ given "description" description ])
  | Image { caption } -> `Assoc (("type", `String "image") :: fields [ given "caption" caption ])
  | Audio { message_text } -> `Assoc [ "type", `String "audio"; "description", `String message_text ]

let display_name name =
  let name = Filename.basename (String.map (function '\\' -> '/' | c -> c) (text name)) in
  match Media_ref_scan.parse_media_reference (Filename.remove_extension name) with
  | Some _ -> "[file]"
  | None -> name

let part ~redact = function
  | Block value -> block (map_block redact value)
  | Embed { has_link; has_image; title; description; fields = values } ->
    let kind = match has_link, has_image with
      | false, false -> "embed"
      | false, true -> "image"
      | true, false -> "link"
      | true, true -> "link_with_image"
    in
    let entries =
      List.map (fun (name, value) ->
        let value =
          if Secret_patterns.is_sensitive_key (String.trim name) then "[REDACTED]" else redact value
        in
        `Assoc [ "name", `String (redact name); "text", `String value ]) values
    in
    `Assoc ([ "type", `String kind; "title", `String (redact title) ]
            @ fields [ given "description" (Option.map redact description) ]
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
  let redact value = hide (text value) in
  let parts = List.map (fun value -> Yojson.Safe.to_string (part ~redact value)) parts in
  String.concat "\n" (if body = "" then parts else redact body :: parts)
