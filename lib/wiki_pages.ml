let extract_updated_header raw =
  let lines = String.split_on_char '\n' raw in
  match lines with
  | first :: rest when String.equal (String.trim first) "---" ->
    let rec scan = function
      | [] -> None
      | line :: _ when String.equal (String.trim line) "---" -> None
      | line :: tl ->
        (match String.index_opt line ':' with
         | Some idx ->
           let key = String.sub line 0 idx |> String.trim |> String.lowercase_ascii in
           if String.equal key "updated"
           then
             let value =
               String.sub line (idx + 1) (String.length line - idx - 1) |> String.trim
             in
             if String.equal value "" then None else Some value
           else scan tl
         | None -> scan tl)
    in
    scan rest
  | _ -> None
;;

let read_file_safe path =
  match Fs_compat.load_file path with
  | content -> Ok content
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception Sys_error msg -> Error msg
  | exception Unix.Unix_error (err, op, _) ->
    Error (Printf.sprintf "%s: %s" op (Unix.error_message err))
;;

type readable_page =
  { slug : string
  ; file : string
  ; sha256 : string
  ; fm : Wiki_page.frontmatter
  ; updated : string
  ; body : string
  ; links : Wiki_link.link list
  ; embeds : Wiki_link.embed list
  ; sources : Wiki_sources.t
  }

type unreadable_page =
  { file : string
  ; reason : string
  }

type loaded_page =
  | Loaded_readable of readable_page
  | Loaded_unreadable of unreadable_page

let load ~base_path =
  match Tool_wiki.list_pages ~base_path with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception Sys_error msg -> Error msg
  | paths ->
    let pages =
      List.filter_map
        (fun path ->
           let file = Filename.basename path in
           match read_file_safe path with
           | Error msg ->
             if Sys.file_exists path
             then
               Some
                 (Loaded_unreadable
                    { file
                    ; reason = Printf.sprintf "the file could not be opened: %s" msg
                    })
             else None
           | Ok raw ->
             (match Wiki_page.parse_frontmatter raw with
              | Error err ->
                Some
                  (Loaded_unreadable
                     { file; reason = Wiki_page.frontmatter_error_to_string err })
              | Ok fm ->
                let slug = Filename.chop_suffix file ".md" in
                let body = Wiki_page.page_body raw in
                let updated =
                  match extract_updated_header raw with
                  | Some value -> value
                  | None -> (fm.created :> string)
                in
                Some
                  (Loaded_readable
                     { slug
                     ; file
                     ; sha256 = Auth.sha256_hash raw
                     ; fm
                     ; updated
                     ; body
                     ; links = Wiki_link.extract body
                     ; embeds = Wiki_link.extract_embeds body
                     ; sources = Wiki_sources.of_body body
                     })))
        paths
    in
    Ok pages
;;
