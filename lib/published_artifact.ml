type format = Markdown | Html | Html_with_scripts
type update = Create | Revise of { id : string; expected_revision : int }
type link_update = Unspecified | Clear | Set of string
type request =
  { update : update; title : string; summary : string; format : format
  ; content : string; task_id : link_update; goal_id : link_update }
type revision =
  { revision : int; title : string; summary : string; format : format
  ; author : string; created_at : string; body : Tool_output.artifact_ref
  ; task_id : string option; goal_id : string option }
type t = { id : string; revisions : revision list }

open Result.Syntax
let format_name = function
  | Markdown -> "markdown"
  | Html -> "html"
  | Html_with_scripts -> "html_with_scripts"
let media_type = function
  | Markdown -> "text/markdown"
  | Html | Html_with_scripts -> "text/html"
let format_of_json = function
  | `String "markdown" -> Ok Markdown
  | `String "html" -> Ok Html
  | `String "html_with_scripts" -> Ok Html_with_scripts
  | _ -> Error "format must be markdown, html or html_with_scripts"

let valid_id = Shared_types.Published_artifact_id.valid
let fresh_id = Shared_types.Published_artifact_id.fresh
let invalid_id_message = Shared_types.Published_artifact_id.invalid_message

let extract_media_refs format content =
  match format with
  | Html | Html_with_scripts -> Media_ref_scan.extract_html_media_refs content
  | Markdown -> Media_ref_scan.extract_markdown_media_refs content

let url ?revision id = Dashboard_link.(path (Artifact { id; revision }))

let shared_view_prefix = "/shared/artifacts/"

let public_url ~public_base ?revision id = public_base ^ url ?revision id

let share_url ~public_base id = public_base ^ shared_view_prefix ^ id

let shared_link ~public_base ~shared id =
  if shared then Option.map (fun base -> share_url ~public_base:base id) public_base
  else None

let configured_share_url ~shared id =
  let public_base =
    Env_config_core.masc_http_base_url_opt ()
    |> Option.map (fun (base : Public_base_url.t) -> base.text)
  in
  shared_link ~public_base ~shared id

let public_link_fields ~public_base ?revision id =
  match public_base with
  | None -> []
  | Some public_base ->
    ("public_url", `String (public_url ~public_base id))
    :: (match revision with
        | None -> []
        | Some revision ->
          [ "public_revision_url", `String (public_url ~public_base ~revision id) ])

let share_fields ~public_base ~shared id =
  ("shared", `Bool shared)
  :: (match shared_link ~public_base ~shared id with
      | Some url -> [ "share_url", `String url ]
      | None -> [])

let fields allowed json =
  Json_decode_fields.object_fields ~context:"published artifact" ~required:[] ~optional:allowed json

let required name fields =
  match List.assoc_opt name fields with
  | Some (`String value) when String.trim value <> "" && String.is_valid_utf_8 value -> Ok value
  | _ -> Error (name ^ " must be a nonblank UTF-8 string")

let optional_text name fields =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`String value) when String.trim value <> "" && String.is_valid_utf_8 value -> Ok (Some value)
  | Some _ -> Error (name ^ " must be a nonblank UTF-8 string when supplied")

let link_update name fields =
  match List.assoc_opt name fields with
  | None -> Ok Unspecified
  | Some `Null -> Ok Clear
  | Some (`String value) when String.trim value <> "" && String.is_valid_utf_8 value -> Ok (Set value)
  | Some _ -> Error (name ^ " must be null or a nonblank UTF-8 string when supplied")

let link_update_fields name = function
  | Unspecified -> []
  | Clear -> [ name, `Null ]
  | Set value -> [ name, `String value ]

let positive name fields =
  match List.assoc_opt name fields with
  | Some (`Int n) when n > 0 -> Ok n
  | _ -> Error (name ^ " must be a positive integer")

let update_of_fields fields =
  match List.assoc_opt "id" fields, List.assoc_opt "expected_revision" fields with
  | None, None -> Ok Create
  | Some (`String id), Some _ when valid_id id ->
    let* expected_revision = positive "expected_revision" fields in
    Ok (Revise { id; expected_revision })
  | _ -> Error "updates require a valid id and expected_revision together"

let request_of_json json =
  let* fields = fields
    ["id"; "expected_revision"; "title"; "summary"; "format"; "content";
     "task_id"; "goal_id"] json in
  let* title = required "title" fields in
  let* summary = required "summary" fields in
  let* content = required "content" fields in
  let* format = format_of_json (Option.value ~default:`Null (List.assoc_opt "format" fields)) in
  let* task_id = link_update "task_id" fields in
  let* goal_id = link_update "goal_id" fields in
  let* update = update_of_fields fields in
  Ok { update; title; summary; format; content; task_id; goal_id }

let revision_fields (r : revision) =
    [ "revision", `Int r.revision; "title", `String r.title
    ; "summary", `String r.summary; "format", `String (format_name r.format)
    ; "author", `String r.author; "created_at", `String r.created_at
    ; "body", Tool_output.normalized_artifact_ref_to_json r.body
    ; "task_id", Json_encode.string_opt r.task_id; "goal_id", Json_encode.string_opt r.goal_id ]

let revision_to_json r = `Assoc (revision_fields r)

let summary_to_json ~id r =
  `Assoc (("id", `String id) :: ("url", `String (url id)) :: revision_fields r)

(* Listing payloads carry metadata and the content-addressed blob identity
   (sha256, bytes, mime) without repeating kilobytes of HTML/Markdown preview
   text per row; single-document reads still return full content and summary. *)
let list_summary_to_json ~id r =
  summary_to_json ~id { r with body = Tool_output.with_preview r.body "" }

let publication_fields ?(media_refs = []) ?(missing_media_refs = []) ~public_base ~id r =
  let missing_fields =
    match List.map Agent_core_sha256.to_hex missing_media_refs with
    | [] -> []
    | missing ->
      [ "missing_media_refs", `List (List.map (fun s -> `String s) missing)
      ; ( "warnings"
        , `List
            [ `String
                (Printf.sprintf
                   "referenced workspace media not found in store: %s"
                   (String.concat ", " missing))
            ] )
      ]
  in
  [ "schema", `String "masc.published_artifact.v1"
  ; "artifact", summary_to_json ~id r
  ; "revision_url", `String (url ~revision:r.revision id)
  ; "media_refs", Json_encode.string_list (List.map Agent_core_sha256.to_hex media_refs)
  ]
  @ public_link_fields ~public_base ~revision:r.revision id
  @ missing_fields

let publication_to_json ?media_refs ?missing_media_refs ~public_base ~id r =
  `Assoc (publication_fields ?media_refs ?missing_media_refs ~public_base ~id r)

let to_json t =
  `Assoc ["id", `String t.id; "revisions", `List (List.map revision_to_json t.revisions)]

let revision_of_json json =
  let* fields = fields
    ["revision"; "title"; "summary"; "format"; "author"; "created_at";
     "body"; "task_id"; "goal_id"] json in
  let* revision = positive "revision" fields in
  let* title = required "title" fields in
  let* summary = required "summary" fields in
  let* author = required "author" fields in
  let* created_at = required "created_at" fields in
  let* format = format_of_json (Option.value ~default:`Null (List.assoc_opt "format" fields)) in
  let* task_id = optional_text "task_id" fields in
  let* goal_id = optional_text "goal_id" fields in
  let* body = match List.assoc_opt "body" fields with
    | Some json ->
      (match Tool_output.normalized_artifact_ref_of_json json with
       | Tool_output.Decoded_normalized_artifact_ref body -> Ok body
       | Tool_output.Not_normalized_artifact_ref
       | Tool_output.Invalid_normalized_artifact_ref _ -> Error "invalid body reference")
    | None -> Error "missing body reference" in
  if not (String.equal body.mime (media_type format)) then Error "body format mismatch"
  else if not (String.is_valid_utf_8 body.preview) then Error "body preview must be valid UTF-8"
  else Ok { revision; title; summary; format; author; created_at; body; task_id; goal_id }

let of_json json =
  let* fields = fields ["id"; "revisions"] json in
  let* id = required "id" fields in
  if not (valid_id id) then Error invalid_id_message
  else
    let* revisions = match List.assoc_opt "revisions" fields with
      | Some (`List (_ :: _ as items)) ->
        let rec loop acc = function
          | [] -> Ok (List.rev acc)
          | json :: rest ->
            let* r = revision_of_json json in
            loop (r :: acc) rest
        in
        loop [] items
      | _ -> Error "revisions must be nonempty" in
    let rec contiguous expected = function
      | [] -> expected = 0
      | (r : revision) :: rest -> r.revision = expected && contiguous (expected - 1) rest in
    if contiguous (List.length revisions) revisions then Ok { id; revisions }
    else Error "revision history must be contiguous and newest first"
