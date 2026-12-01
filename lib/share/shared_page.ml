(* A wiki page as the shared routes show it. See shared_page.mli. *)

module String_map = Map.Make (String)

type t =
  { slug : string
  ; sha256 : string
  ; title : string
  ; summary : string
  ; revision : int
  ; tags : string list
  ; body : string
  ; media_refs : string list
  }

type refusal =
  | Not_chosen
  | Unreadable of Wiki_page.frontmatter_error

let selected config ~slug = Share_config.mem_wiki_page config slug

let of_file config ~slug ~raw =
  if not (selected config ~slug)
  then Error Not_chosen
  else (
    match Wiki_page.parse_frontmatter raw with
    | Error error -> Error (Unreadable error)
    | Ok (frontmatter : Wiki_page.frontmatter) ->
      let body = Wiki_page.page_body raw in
      Ok
        { slug
        ; sha256 = Auth.sha256_hash raw
        ; title = (frontmatter.title :> string)
        ; summary = (frontmatter.summary :> string)
        ; revision = frontmatter.revision
        ; tags =
            List.map (fun (tag : Wiki_page.Tag.t) -> (tag :> string)) frontmatter.tags
        ; body
        ; media_refs = Wiki_link.page_media_refs body
        })
;;

let slug t = t.slug
let title t = t.title
let summary t = t.summary
let tags t = t.tags
let body t = t.body
let media_refs t = t.media_refs
let strings values = `List (List.map (fun value -> `String value) values)

let row_fields t : (string * Yojson.Safe.t) list =
  [ "slug", `String t.slug
  ; "title", `String t.title
  ; "summary", `String t.summary
  ; "revision", `Int t.revision
  ; "tags", strings t.tags
  ]
;;

let to_yojson t : Yojson.Safe.t =
  `Assoc
    [ "slug", `String t.slug
    ; "sha256", `String t.sha256
    ; "body_markdown", `String t.body
    ; ( "frontmatter"
      , `Assoc
          [ "title", `String t.title
          ; "revision", `Int t.revision
          ; "tags", strings t.tags
          ] )
    ; "media_refs", strings t.media_refs
    ]
;;

let tag_counts pages =
  List.fold_left
    (fun counts page ->
       List.fold_left
         (fun counts tag ->
            String_map.update
              tag
              (fun count -> Some (1 + Option.value count ~default:0))
              counts)
         counts
         page.tags)
    String_map.empty
    pages
  |> String_map.bindings
  |> List.sort (fun (left_name, left) (right_name, right) ->
    match Int.compare right left with
    | 0 -> String.compare left_name right_name
    | order -> order)
;;
