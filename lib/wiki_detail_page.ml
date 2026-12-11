(* One wiki page, read for the dashboard route [GET /api/v1/wiki/:slug] and the
   GraphQL field [Query.wikiPage]. *)

open Wiki_pages

type link_kind =
  | Link_page
  | Link_own_file
  | Link_external
  | Link_invalid_name
  | Link_unsupported of string

type link_view =
  { text : string
  ; kind : link_kind
  ; target : string
  ; raw : string
  ; line : int
  ; exists : bool option
  }

type embed_kind =
  | Embed_media of { path : string option }
  | Embed_wiki
  | Embed_artifact
  | Embed_invalid of Wiki_link.embed_kind
  | Embed_unsupported of string

type embed_view =
  { kind : embed_kind
  ; target : string
  ; label : string option
  ; syntax : Wiki_link.embed_syntax
  ; raw : string
  ; line : int
  ; exists : bool option
  }

type t =
  { slug : string
  ; file : string
  ; fm : Wiki_page.frontmatter
  ; updated : string
  ; sha256 : string
  ; body : string
  ; outgoing_links : link_view list
  ; embeds : embed_view list
  ; media_refs : string list
  ; backlinks : string list
  ; sources : Wiki_sources.t
  ; findings : Wiki_lint.finding list
  }

type error =
  | Invalid_slug of string
  | Not_found of string
  | Unreadable of string
  | Unavailable of string

let error_message = function
  | Invalid_slug msg | Not_found msg | Unreadable msg | Unavailable msg -> msg
;;

let link_view ~graph (link : Wiki_link.link) =
  let kind, target, exists =
    match link.target with
    | Wiki_link.Page slug -> Link_page, slug, Some (Wiki_graph.file_exists graph slug)
    | Wiki_link.Own_file f -> Link_own_file, f, None
    | Wiki_link.External url -> Link_external, url, None
    | Wiki_link.Invalid_name raw -> Link_invalid_name, raw, Some false
    | Wiki_link.Unsupported shape -> Link_unsupported shape, link.raw, None
  in
  { text = link.text; kind; target; raw = link.raw; line = link.line; exists }
;;

let embed_view ~graph ~base_path ~artifact_exists (embed : Wiki_link.embed) =
  let view kind target exists =
    { kind
    ; target
    ; label = embed.label
    ; syntax = embed.syntax
    ; raw = embed.raw
    ; line = embed.line
    ; exists
    }
  in
  match embed.target with
  | Wiki_link.Media_embed reference ->
    let exists, path =
      match Workspace_media.resolve_path ~base_path reference with
      | Ok (Some path) -> Some true, Some path
      | Ok None -> Some false, None
      | Error _ -> None, None
    in
    view (Embed_media { path }) (Workspace_media.sha256 reference) exists
  | Wiki_link.Wiki_embed slug ->
    view Embed_wiki slug (Some (Wiki_graph.file_exists graph slug))
  | Wiki_link.Artifact_embed id ->
    let exists =
      match artifact_exists id with
      | Ok present -> Some present
      | Error _ -> None
    in
    view Embed_artifact id exists
  | Wiki_link.Invalid_embed { kind; raw } -> view (Embed_invalid kind) raw (Some false)
  | Wiki_link.Unsupported_embed { scheme; raw } ->
    view (Embed_unsupported scheme) raw None
;;

let backlinks_for ~pages target_slug =
  pages
  |> List.filter_map (function
       | Loaded_unreadable _ -> None
       | Loaded_readable p ->
         if String.equal p.slug target_slug
         then None
         else
           let links_to_target =
             List.exists
               (fun (link : Wiki_link.link) ->
                  match link.target with
                  | Wiki_link.Page dst -> String.equal dst target_slug
                  | Wiki_link.Own_file _
                  | Wiki_link.External _
                  | Wiki_link.Invalid_name _
                  | Wiki_link.Unsupported _ -> false)
               p.links
           in
           let embeds_target =
             List.exists
               (fun (embed : Wiki_link.embed) ->
                  match embed.target with
                  | Wiki_link.Wiki_embed dst -> String.equal dst target_slug
                  | Wiki_link.Media_embed _
                  | Wiki_link.Artifact_embed _
                  | Wiki_link.Invalid_embed _
                  | Wiki_link.Unsupported_embed _ -> false)
               p.embeds
           in
           if links_to_target || embeds_target then Some p.slug else None)
  |> List.sort String.compare
;;

let of_readable ~base_path ~slug ~graph ~pages ~all_findings (p : readable_page) =
  let artifact_exists = Wiki_lint_page.artifact_exists_in ~base_path in
  { slug
  ; file = p.file
  ; fm = p.fm
  ; updated = p.updated
  ; sha256 = p.sha256
  ; body = p.body
  ; outgoing_links = List.map (link_view ~graph) p.links
  ; embeds = List.map (embed_view ~graph ~base_path ~artifact_exists) p.embeds
  ; media_refs = Wiki_link.page_media_refs p.body
  ; backlinks = backlinks_for ~pages slug
  ; sources = p.sources
  ; findings =
      List.filter (fun f -> String.equal (Wiki_lint.subject f) slug) all_findings
  }
;;

let read ~base_path ~slug =
  match Wiki_page_name.validate_page_name slug with
  | Error err -> Error (Invalid_slug (Wiki_page_name.page_name_error_to_string slug err))
  | Ok valid_slug ->
    (match Wiki_lint_page.load_stored ~base_path with
     | Error msg -> Error (Unavailable msg)
     | Ok stored ->
       let pages = stored.Wiki_lint_page.pages in
       let found =
         List.find_opt
           (function
             | Loaded_readable p -> String.equal p.slug valid_slug
             | Loaded_unreadable u -> String.equal u.file (valid_slug ^ ".md"))
           pages
       in
       (match found with
        | None ->
          Error (Not_found (Printf.sprintf "wiki page %S not found" valid_slug))
        | Some (Loaded_unreadable u) ->
          Error
            (Unreadable
               (Printf.sprintf "wiki page %s is unreadable: %s" u.file u.reason))
        | Some (Loaded_readable p) ->
          let { Wiki_lint_page.graph; all_findings; _ } =
            Wiki_lint_page.lint_stored ~base_path stored
          in
          Ok
            (of_readable ~base_path ~slug:valid_slug ~graph ~pages ~all_findings p)))
;;

let frontmatter_to_json ~updated (fm : Wiki_page.frontmatter) =
  `Assoc
    [ "title", `String (fm.title :> string)
    ; "summary", `String (fm.summary :> string)
    ; "source", `String (Wiki_page.source_to_string fm.source)
    ; "author", `String (fm.author :> string)
    ; "created", `String (fm.created :> string)
    ; "updated", `String updated
    ; "revision", `Int fm.revision
    ; "tags", `List (List.map (fun (t : Wiki_page.Tag.t) -> `String (t :> string)) fm.tags)
    ]
;;

let link_to_json (link : link_view) =
  let kind =
    match link.kind with
    | Link_page -> "page"
    | Link_own_file -> "own_file"
    | Link_external -> "external"
    | Link_invalid_name -> "invalid_name"
    | Link_unsupported shape -> "unsupported:" ^ shape
  in
  `Assoc
    [ "text", `String link.text
    ; "kind", `String kind
    ; "target", `String link.target
    ; "raw", `String link.raw
    ; "line", `Int link.line
    ; "exists", Json_util.bool_opt_to_json link.exists
    ]
;;

let embed_to_json (embed : embed_view) =
  let kind, extra =
    match embed.kind with
    | Embed_media { path } -> "media", [ "path", Json_util.string_opt_to_json path ]
    | Embed_wiki -> "wiki", []
    | Embed_artifact -> "artifact", []
    | Embed_invalid meant ->
      "invalid", [ "embed_kind", `String (Wiki_link.embed_kind_to_string meant) ]
    | Embed_unsupported scheme -> "unsupported", [ "scheme", `String scheme ]
  in
  `Assoc
    ([ "kind", `String kind
     ; "target", `String embed.target
     ; "label", Json_util.string_opt_to_json embed.label
     ; "syntax", `String (Wiki_link.embed_syntax_to_string embed.syntax)
     ; "raw", `String embed.raw
     ; "line", `Int embed.line
     ; "exists", Json_util.bool_opt_to_json embed.exists
     ]
     @ extra)
;;

let to_json t =
  `Assoc
    [ "page", `String t.slug
    ; "slug", `String t.slug
    ; "file", `String t.file
    ; "frontmatter", frontmatter_to_json ~updated:t.updated t.fm
    ; "sha256", `String t.sha256
    ; "body_markdown", `String t.body
    ; "outgoing_links", `List (List.map link_to_json t.outgoing_links)
    ; "embeds", `List (List.map embed_to_json t.embeds)
    ; "media_refs", `List (List.map (fun s -> `String s) t.media_refs)
    ; "backlinks", `List (List.map (fun s -> `String s) t.backlinks)
    ; ( "sources"
      , `Assoc
          [ "references", `Int t.sources.references; "hearsay", `Int t.sources.hearsay ] )
    ; "lint_findings", `List (List.map Wiki_lint_page.finding_to_json t.findings)
    ]
;;
