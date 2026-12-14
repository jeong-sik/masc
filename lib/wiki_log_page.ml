module String_map = Map.Make (String)

let read_file path =
  match Fs_compat.load_file path with
  | content -> Ok content
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception Sys_error msg -> Error msg
  | exception Unix.Unix_error (err, op, _) ->
    Error (Printf.sprintf "%s: %s" op (Unix.error_message err))
;;

(* The author and the trailing note of each [## [stamp] action rN | page |
   author | note] line, keyed by [action rN|page]. [Wiki_log] keeps them as
   free text it never splits, so they are read from the raw lines for display
   and the parsed fields stay the authority. *)
let raw_log_author_and_note raw =
  let lines = String.split_on_char '\n' raw in
  List.fold_left
    (fun acc raw_line ->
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
              String_map.add key (author, note) acc
            | None -> acc)
         | _ -> acc)
       else acc)
    String_map.empty
    lines
;;

type parsed_log =
  { raw : string
  ; log : Wiki_log.t
  ; total_lines : int
  ; extras : (string * string) String_map.t
  ; indexed_rev : (int * Wiki_log.line) list
  }

let empty_parsed =
  { raw = ""
  ; log = Wiki_log.empty
  ; total_lines = 0
  ; extras = String_map.empty
  ; indexed_rev = []
  }
;;

let log_cache : parsed_log File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:16 ()
;;

let read_parsed ~base_path =
  let path = Filename.concat (Tool_wiki.wiki_root ~base_path) Wiki_journal.log_file in
  if not (Sys.file_exists path)
  then (
    File_version_cache.Strict.forget log_cache path;
    Ok empty_parsed)
  else
    File_version_cache.Strict.load_regular log_cache path ~decode:(fun () ->
      match read_file path with
      | Error detail ->
        Error (Printf.sprintf "log.md exists but could not be read: %s" detail)
      | Ok raw ->
        let log = Wiki_log.parse ~minute_time:Wiki_log_clock.local_minute raw in
        let extras = raw_log_author_and_note raw in
        let total_lines = List.length log.Wiki_log.lines in
        let indexed_rev =
          List.rev (List.mapi (fun idx line -> idx, line) log.Wiki_log.lines)
        in
        Ok { raw; log; total_lines; extras; indexed_rev })
;;

let read_raw ~base_path =
  Result.map (fun parsed -> parsed.raw, parsed.log) (read_parsed ~base_path)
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

let take_matching ~limit ~before_idx ~page indexed_rev =
  let rec loop remaining acc = function
    | [] -> List.rev acc
    | _ when remaining <= 0 -> List.rev acc
    | (idx, (line : Wiki_log.line)) :: rest ->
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
      if before_ok && page_ok
      then loop (remaining - 1) ((idx, line) :: acc) rest
      else loop remaining acc rest
  in
  loop limit [] indexed_rev
;;

let read ?(limit = default_limit) ?before_idx ?page ~base_path () =
  let limit = max 1 (min max_limit limit) in
  match read_parsed ~base_path with
  | Error _ as err -> err
  | Ok parsed ->
    let filtered = take_matching ~limit ~before_idx ~page parsed.indexed_rev in
    let entries =
      List.map
        (fun (idx, (line : Wiki_log.line)) ->
           let key = Printf.sprintf "%s r%d|%s" line.action line.revision line.page in
           let author, note =
             match String_map.find_opt key parsed.extras with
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
      { total_lines = parsed.total_lines
      ; unknown_action = parsed.log.unknown_action
      ; unreadable_line = parsed.log.unreadable_line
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
