let read_file path =
  match Fs_compat.load_file path with
  | content -> Ok content
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception Sys_error msg -> Error msg
  | exception Unix.Unix_error (err, op, _) ->
    Error (Printf.sprintf "%s: %s" op (Unix.error_message err))
;;

let read_raw ~base_path =
  let path = Filename.concat (Tool_wiki.wiki_root ~base_path) Wiki_journal.log_file in
  if not (Sys.file_exists path)
  then Ok ("", Wiki_log.empty)
  else (
    match read_file path with
    | Error detail ->
      Error (Printf.sprintf "log.md exists but could not be read: %s" detail)
    | Ok raw ->
      Ok (raw, Wiki_log.parse ~minute_time:Wiki_log_clock.local_minute raw))
;;

type entry =
  { idx : int
  ; written_at : float
  ; action : string
  ; revision : int
  ; page : string
  ; author : string option
  ; note : string option
  }

type t =
  { total_lines : int
  ; unknown_action : int
  ; unreadable_line : int
  ; limit : int
  ; entries : entry list
  }

let default_limit = 100
let max_limit = 500

(* The author and the trailing note of each [## [stamp] action rN | page |
   author | note] line, keyed by [action rN|page]. [Wiki_log] keeps them as
   free text it never splits, so they are read from the raw lines for display
   and the parsed fields stay the authority. *)
let raw_log_author_and_note raw =
  let lines = String.split_on_char '\n' raw in
  let tbl = Hashtbl.create 64 in
  List.iter
    (fun raw_line ->
       let trimmed = String.trim raw_line in
       if String.starts_with ~prefix:"## [" trimmed
       then (
         match String.split_on_char '|' trimmed with
         | head :: page_seg :: author_seg :: note_rest ->
           let page = String.trim page_seg in
           let author = String.trim author_seg in
           let note = String.trim (String.concat "|" note_rest) in
           (match String.index_opt head ']' with
            | Some close_idx ->
              let after =
                String.sub head (close_idx + 1) (String.length head - close_idx - 1)
                |> String.trim
              in
              let key = after ^ "|" ^ page in
              Hashtbl.replace tbl key (author, note)
            | None -> ())
         | _ -> ()))
    lines;
  tbl
;;

let read ?(limit = default_limit) ?before_idx ?page ~base_path () =
  let limit = max 1 (min max_limit limit) in
  match read_raw ~base_path with
  | Error _ as err -> err
  | Ok (raw, log) ->
    let extras = raw_log_author_and_note raw in
    let indexed = List.mapi (fun idx line -> idx, line) log.Wiki_log.lines in
    let filtered =
      indexed
      |> List.filter (fun (idx, (line : Wiki_log.line)) ->
           let before_ok =
             match before_idx with
             | None -> true
             | Some cutoff -> idx < cutoff
           in
           let page_ok =
             match page with
             | None -> true
             | Some wanted -> String.equal line.page wanted
           in
           before_ok && page_ok)
      |> List.rev
      |> List.take limit
    in
    let entries =
      List.map
        (fun (idx, (line : Wiki_log.line)) ->
           let key = Printf.sprintf "%s r%d|%s" line.action line.revision line.page in
           let author, note =
             match Hashtbl.find_opt extras key with
             | Some (a, n) -> Some a, Some n
             | None -> None, None
           in
           { idx
           ; written_at = line.written_at
           ; action = line.action
           ; revision = line.revision
           ; page = line.page
           ; author
           ; note
           })
        filtered
    in
    Ok
      { total_lines = List.length log.lines
      ; unknown_action = log.unknown_action
      ; unreadable_line = log.unreadable_line
      ; limit
      ; entries
      }
;;

let to_json (t : t) =
  `Assoc
    [ "total_lines", `Int t.total_lines
    ; "unknown_action", `Int t.unknown_action
    ; "unreadable_line", `Int t.unreadable_line
    ; "limit", `Int t.limit
    ; ( "entries"
      , `List
          (List.map
             (fun (e : entry) ->
                `Assoc
                  [ "idx", `Int e.idx
                  ; "written_at_unix", `Float e.written_at
                  ; "action", `String e.action
                  ; "revision", `Int e.revision
                  ; "page", `String e.page
                  ; "author", Json_util.string_opt_to_json e.author
                  ; "note", Json_util.string_opt_to_json e.note
                  ])
             t.entries) )
    ]
;;
