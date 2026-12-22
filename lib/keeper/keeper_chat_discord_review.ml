type part = Yojson.Safe.t

(* The reviewer needs the visible words, not the means to fetch the
   underlying resource. Keep URLs out even when repeated in Markdown. *)
let links =
  let open Re in
  let prefixes =
    [ "https://"; "http://"; "attachment://"; Attachment_store.url_prefix
    ; Voice_bridge_core.voice_audio_path_prefix; Media_ref_scan.media_path_prefix ]
  in
  compile (seq [ no_case (alt (List.map str prefixes)); rep (compl [ space ]) ])

let attachment =
  Re.compile (Re.seq [ Re.str Attachment_store.id_prefix; Re.rep1 Re.xdigit ])

let hide_id matched =
  let value = Re.Group.get matched 0 in
  match Media_ref_scan.parse_attachment_reference value with
  | Some _ -> "[file]"
  | None -> value

let private_text private_refs =
  let exact =
    match List.filter (fun value -> value <> "") private_refs |> List.sort_uniq String.compare with
    | [] -> Fun.id
    | refs ->
      let pattern = Re.compile (Re.longest (Re.alt (List.map Re.str refs))) in
      Re.replace_string pattern ~by:"[private]"
  in
  fun text ->
    Observability_redact.redact_text text
    |> Re.replace_string links ~by:"[link]"
    |> Re.replace attachment ~f:hide_id
    |> exact

let description = function
  | Some value -> [ "description", `String value ]
  | None -> []

let embed (value : Discord_rest_client.embed) =
  let kind = match value.url, value.image with
    | None, None -> "embed"
    | None, Some _ -> "image"
    | Some _, None -> "link"
    | Some _, Some _ -> "link_with_image"
  in
  let fields =
    List.map (fun (name, text, _) -> `Assoc [ name, `String text ]) value.fields
  in
  `Assoc ([ "type", `String kind; "title", `String value.title ]
          @ description value.description
          @ if fields = [] then [] else [ "fields", `List fields ])

let file ~media_type ~bytes ~description:title =
  `Assoc ([ "type", `String "file"; "media_type", `String media_type; "bytes", `Int bytes ]
          @ description title)

let audio ~message_text = `Assoc [ "type", `String "audio"; "description", `String message_text ]
let unavailable = `Assoc [ "type", `String "file_unavailable" ]

let release review ~text ~parts ~private_refs =
  let withheld =
    Error (Discord_rest_client.Other
      { request_id = "keeper_chat_discord.not_released"
      ; reason = "Discord reply was not released"; body_bytes = 0 })
  in
  if text = "" && parts = [] then Ok ()
  else
    try
      let redact = private_text private_refs in
      let safe = Secret_patterns.redact_json_with ~on_string:redact in
      let parts = List.map (fun part -> Yojson.Safe.to_string (safe part)) parts in
      let draft = String.concat "\n" (if text = "" then parts else redact text :: parts) in
      match review ~draft with Ok () -> Ok () | Error _ -> withheld
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | _ -> withheld
