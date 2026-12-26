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

(* The parser decodes query names before classification. Keep the markers
   readable, including when a block description is projected a second time. *)
let pct_encoder =
  let markers component = `Custom (component, "[]", "") in
  Uri.pct_encoder ~path:(markers `Path) ~query_key:(markers `Query_key)
    ~query_value:(markers `Query_value) ~fragment:(markers `Fragment) ()

(* The reviewer decides on the text, so it is masked as a question is: what
   stands around a secret stays in view. *)
let mask = Prose_text_mask.redact

(* A secret that the message still carries has a marker of its own.
   [[REDACTED]] says that the value is not in the message. *)
let credential = "[credential]"
let taken_out = Re.compile (Re.str "[REDACTED]")

(* A link in a text also takes the signs right behind it: the [)] of a Markdown
   link, a full stop, a Korean particle. Behind a marker they are no secret. *)
let is_carried value =
  let left = Re.replace_string taken_out ~by:"" value in
  value <> ""
  && (String.equal left value || String.exists Secret_patterns.is_word_char (Uri.pct_decode left))

let carried value = if is_carried value then credential else value

(* The user in [https://me@host]. It ends at the last [@] in front of the path, and a
   browser reads a backslash as the start of the path too. *)
let user_of_link =
  let open Re in
  compile
    (seq [ bos; group (seq [ rep1 (compl [ set ":/" ]); str "://" ])
         ; group (rep (compl [ set "/?#\\" ])); char '@' ])

(* Where the value of a parameter begins in a URL as [Uri.to_string] prints it. A
   value can be a URL with parameters of its own, and the [&] between those is
   printed as [%26]. A sign-in link can carry its token behind the [#]. *)
let parameter =
  let open Re in
  compile
    (seq [ alt [ set "?&#"; str "%26" ]; group (rep1 (compl [ set "?&#=" ])); char '=' ])

let value_end = Re.compile (Re.alt [ Re.set "&#"; Re.eos ])

(* A parameter without a value stands in front of the name of the next one. *)
let names_a_secret name =
  String.split_on_char '&' (Uri.pct_decode name)
  |> List.exists Secret_patterns.is_sensitive_config_key

let hide_parameters url =
  let shown = Buffer.create (String.length url) in
  let rec copy_from first =
    match Re.exec_opt ~pos:first parameter url with
    | None -> Buffer.add_substring shown url first (String.length url - first)
    | Some found ->
      let value = Re.Group.stop found 0 in
      Buffer.add_substring shown url first (value - first);
      if names_a_secret (Re.Group.get found 1)
      then (
        let past = Re.Group.start (Re.exec ~pos:value value_end url) 0 in
        Buffer.add_string shown (carried (String.sub url value (past - value)));
        copy_from past)
      else copy_from value
  in
  copy_from 0;
  Buffer.contents shown

(* The uri library ends a host at what it cannot hold, gives the rest to the
   path, and prints a "/" in front of it. That slash would show the reviewer
   another server than the one the message names. *)
let as_named uri =
  let shown = Uri.to_string ~pct_encoder uri in
  let path = Uri.path uri in
  if String.equal path "" || String.starts_with ~prefix:"/" path then shown
  else
    let server =
      Uri.to_string ~pct_encoder (Uri.with_uri ~path:None ~query:None ~fragment:None uri)
    in
    let rest = String.length server + 1 in
    server ^ String.sub shown rest (String.length shown - rest)

let destination raw =
  let user, link =
    match Re.exec_opt user_of_link raw with
    | None -> "", raw
    | Some found ->
      let front = Re.Group.get found 0 and user = Re.Group.get found 2 in
      let behind = Re.Group.stop found 0 in
      (* A user with a password is taken out of a message. *)
      let goes_out =
        is_carried user && String.equal (Secret_patterns.redact_text front) front
      in
      ( (if goes_out then credential ^ " " else "")
      , Re.Group.get found 1 ^ String.sub raw behind (String.length raw - behind) )
  in
  (* What the message's own cleaner takes out of the link as it is written gets the
     marker of a value that is gone. A secret that shows only once the link is decoded
     goes out with it. *)
  match Url_text.read (Secret_patterns.redact_text link) with
  | None -> Private
  | Some uri ->
  match Uri.scheme uri, Uri.host uri with
  | Some ("https" | "http"), Some host
    when host <> "" && not (Re.execp private_paths (Uri.pct_decode (Uri.path uri))) ->
    Public (user
            ^ (as_named uri
               |> Secret_patterns.redact_structural_values ~replacement:credential
               |> hide_parameters))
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

type restart = New_run | New_attempt

let retained_refs restart refs =
  match restart with
  | New_run -> []
  | New_attempt -> refs

let hide_refs refs =
  let expanded =
    List.concat_map (fun value ->
      let value = String.trim value in
      match Media_ref_scan.parse_attachment_reference value with
      | Some reference ->
        [ value; Agent_core_sha256.to_hex (Media_ref_scan.reference_sha256 reference) ]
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
  let media =
    hide_refs
      (List.map Agent_core_sha256.to_hex (Media_ref_scan.extract_bare_media_digests value))
  in
  value
  |> Re.replace links ~f:(fun group -> display (destination (Re.Group.get group 0)))
  |> Re.replace attachment ~f:hide_id
  |> media
  |> mask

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
          if Secret_patterns.is_sensitive_key name then carried value else redact value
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
