(** Tool_wiki - Wiki operations

    Manages the pages at [<base>/.masc/wiki/<page>.md]
    - The writer names the page; the name is the file name and never changes
    - Every page carries a [source] from [wiki_source]
    - YAML frontmatter records who wrote the page, when, why, a one-line
      summary and the page revision
    - A page is created once and then updated against the revision the
      writer read
*)

open Printf

(* The page contract and the page names live in [Wiki_page] and
   [Wiki_page_name]; this module re-exports them so every caller, and the
   interface below, keeps the names it had. *)
type wiki_source = Wiki_page.wiki_source =
  | Direct_experience
  | Research
  | Experiment
  | Observation

let source_to_string = Wiki_page.source_to_string
let valid_source_strings = Wiki_page.valid_source_strings
let source_of_string_opt = Wiki_page.source_of_string_opt

module Line = Wiki_page.Line
module Tag = Wiki_page.Tag

type frontmatter = Wiki_page.frontmatter = {
  title: Line.t;
  summary: Line.t;
  source: wiki_source;
  author: Line.t;
  created: Line.t;
  revision: int;
  tags: Tag.t list;
}

type frontmatter_error = Wiki_page.frontmatter_error

let parse_frontmatter = Wiki_page.parse_frontmatter
let frontmatter_error_to_string = Wiki_page.frontmatter_error_to_string
let describe_unreadable = Wiki_page.describe_unreadable
let render_page = Wiki_page.render_page
let page_body = Wiki_page.page_body

type page_name_error = Wiki_page_name.page_name_error =
  | Empty_page_name
  | Bad_page_characters
  | Dash_at_edge
  | Reserved_page_name

let validate_page_name = Wiki_page_name.validate_page_name
let page_name_error_to_string = Wiki_page_name.page_name_error_to_string

type context = {
  base_path: string;
  agent_name: string;
}

(* Paths. [base_path] is the workspace the caller already resolved, the same
   one every other tool in the request reads. *)
let wiki_root ~base_path = Config_dir_resolver.wiki_dir ~base_path

let max_page_bytes = Wiki_page.max_page_bytes

let read_fd_bounded ~max_bytes fd =
  let ic = Unix.in_channel_of_descr fd in
  (* fun-protect-finally-ok: synchronous descriptor read, no Eio effects. *)
  Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
    let buf = Buffer.create (min 8192 max_bytes) in
    let chunk = Bytes.create (min 8192 (max 1 max_bytes)) in
    let rec loop total =
      let want = min (Bytes.length chunk) (max_bytes - total + 1) in
      match input ic chunk 0 want with
      | 0 -> Ok (Buffer.contents buf)
      | n ->
        let next_total = total + n in
        if next_total > max_bytes
        then Error (Printf.sprintf "wiki page exceeds %d-byte limit" max_bytes)
        else (
          Buffer.add_subbytes buf chunk 0 n;
          loop next_total)
    in
    loop 0)
;;

let open_regular_page_fd ~max_bytes path =
  match Unix.lstat path with
  | exception Unix.Unix_error (error, operation, _) ->
    Error (Printf.sprintf "%s: %s" operation (Unix.error_message error))
  | { Unix.st_kind; _ } when st_kind <> Unix.S_REG ->
    Error "wiki page must be a regular file (symlinks and directories are rejected)"
  | { Unix.st_size; _ } when st_size < 0 || st_size > max_bytes ->
    Error (Printf.sprintf "wiki page exceeds %d-byte limit (%d bytes)" max_bytes st_size)
  | lstat_st ->
    (match Tool_blob_store.open_readonly_nofollow_nonblock path with
     | exception Unix.Unix_error (error, operation, _) ->
       Error (Printf.sprintf "%s: %s" operation (Unix.error_message error))
     | fd ->
       (match Unix.fstat fd with
        | exception Unix.Unix_error (error, operation, _) ->
          (try Unix.close fd with Unix.Unix_error _ -> ());
          Error (Printf.sprintf "%s: %s" operation (Unix.error_message error))
        | fstat_st ->
          if fstat_st.st_kind <> Unix.S_REG
             || fstat_st.st_dev <> lstat_st.st_dev
             || fstat_st.st_ino <> lstat_st.st_ino
          then (
            (try Unix.close fd with Unix.Unix_error _ -> ());
            Error "wiki page changed or is not a regular file")
          else if fstat_st.st_size < 0 || fstat_st.st_size > max_bytes
          then (
            (try Unix.close fd with Unix.Unix_error _ -> ());
            Error
              (Printf.sprintf "wiki page exceeds %d-byte limit (%d bytes)"
                 max_bytes fstat_st.st_size))
          else Ok (fd, fstat_st)))
;;

let load_regular_page path =
  match open_regular_page_fd ~max_bytes:max_page_bytes path with
  | Error _ as err -> err
  | Ok (fd, _) ->
    (try read_fd_bounded ~max_bytes:max_page_bytes fd with
     | Sys_error detail -> Error detail
     | Unix.Unix_error (error, operation, _) ->
       Error (Printf.sprintf "%s: %s" operation (Unix.error_message error)))
;;

type unread =
  | Gone
  | Unopened of string

(* Asked again after the failed read: anything but a regular file in its place
   is no page any more. A stat that fails for another reason than "no such
   file" cannot say that the page is gone. *)
let unread path message =
  match Unix.lstat path with
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Gone
  | { Unix.st_kind; _ } when st_kind <> Unix.S_REG -> Gone
  | _ | exception Unix.Unix_error _ ->
    Unopened (sprintf "the file could not be opened: %s" message)
;;

let read_page path = Result.map_error (unread path) (load_regular_page path)

(* Verify that neither [<base>/.masc] nor [<base>/.masc/wiki] is a symlink or
   non-directory file. Returns [Ok `Missing] if either directory does not yet
   exist, [Ok `Present] if both exist as real directories, or [Error msg] on
   symlinks, non-directories, or stat errors. *)
let verify_wiki_root_is_regular_dir ~base_path =
  let root = wiki_root ~base_path in
  let masc_dir = Filename.dirname root in
  match Unix.lstat masc_dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok `Missing
  | exception Unix.Unix_error (error, operation, _) ->
    Error (Printf.sprintf "%s: %s" operation (Unix.error_message error))
  | masc_st when masc_st.Unix.st_kind <> Unix.S_DIR ->
    Error (masc_dir ^ ": Not a directory (symlinks are rejected)")
  | _ ->
    (match Unix.lstat root with
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok `Missing
     | exception Unix.Unix_error (error, operation, _) ->
       Error (Printf.sprintf "%s: %s" operation (Unix.error_message error))
     | root_st ->
       if root_st.Unix.st_kind = Unix.S_DIR
       then Ok `Present
       else Error (root ^ ": Not a directory (symlinks are rejected)"))
;;

(* Every regular page file in the wiki, in name order. Only the wiki's own two
   files ([index.md], [log.md]) are left out; symlinks, directories and other
   non-regular files are excluded via [lstat]. A file above [max_page_bytes] is
   listed, and [read_page] says why it does not open.
   An [lstat] that fails on a file that is still there fails the listing. *)
let list_pages ~base_path =
  let dir = wiki_root ~base_path in
  match verify_wiki_root_is_regular_dir ~base_path with
  | Ok `Missing -> []
  | Error msg -> raise (Sys_error msg)
  | Ok `Present ->
    Sys.readdir dir
    |> Array.to_list
    |> List.filter (fun f ->
      Filename.check_suffix f ".md" && not (Wiki_journal.is_own_file f))
    |> List.sort String.compare
    |> List.filter_map (fun f ->
      let full = Filename.concat dir f in
      match Unix.lstat full with
      | { Unix.st_kind = Unix.S_REG; _ } -> Some full
      | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } -> None
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None
      | exception Unix.Unix_error (error, operation, _) ->
        raise
          (Sys_error (sprintf "%s: %s: %s" full operation (Unix.error_message error))))

(* What the index says about each file: a page gives its title and summary,
   a file that does not open or whose header does not read gives the reason.
   Reads at most [frontmatter_read_limit] header bytes and caches parsed
   frontmatter in memory keyed by [(path, mtime, size)]. A file that vanishes
   between the listing and the read is left out. *)
let frontmatter_read_limit = 8192

type cached_frontmatter = {
  mtime : float;
  size : int;
  parsed : (frontmatter, frontmatter_error) result;
  last_accessed : int;
}

let max_frontmatter_cache_entries = 1024
let frontmatter_cache_mutex = Stdlib.Mutex.create ()
let frontmatter_cache : (string, cached_frontmatter) Hashtbl.t = Hashtbl.create 64
let frontmatter_cache_clock = ref 0

let invalidate_frontmatter_cache path =
  Stdlib.Mutex.protect frontmatter_cache_mutex (fun () ->
    Hashtbl.remove frontmatter_cache path)

let read_frontmatter_cached path =
  let uncached () =
    invalidate_frontmatter_cache path;
    Result.map parse_frontmatter (read_page path)
  in
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> uncached ()
  | { Unix.st_kind; st_size = size; _ }
    when st_kind <> Unix.S_REG || size < 0 || size > max_page_bytes -> uncached ()
  | { Unix.st_mtime = mtime; st_size = size; _ } ->
    let cached =
      Stdlib.Mutex.protect frontmatter_cache_mutex (fun () ->
        match Hashtbl.find_opt frontmatter_cache path with
        | Some entry when Float.equal entry.mtime mtime && entry.size = size ->
          incr frontmatter_cache_clock;
          Hashtbl.replace
            frontmatter_cache
            path
            { entry with last_accessed = !frontmatter_cache_clock };
          Some entry.parsed
        | Some _ | None -> None)
    in
    (match cached with
     | Some parsed -> Ok parsed
     | None ->
       let len = Int.min (Int.max 0 size) frontmatter_read_limit in
       let slice_res =
         if len <= 0 then Ok ""
         else
           match open_regular_page_fd ~max_bytes:max_page_bytes path with
           | Error _ as err -> err
           | Ok (fd, _) ->
             let ic = Unix.in_channel_of_descr fd in
             Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
               try
                 let buf = Bytes.create len in
                 let n = input ic buf 0 len in
                 Ok (Bytes.sub_string buf 0 n)
               with
               | Sys_error detail -> Error detail)
       in
       let read =
         match slice_res with
         | Error message -> Error (unread path message)
         | Ok slice ->
           (match parse_frontmatter slice with
            | Error _ when size > frontmatter_read_limit ->
              Result.map parse_frontmatter (read_page path)
            | (Ok _ | Error _) as parsed -> Ok parsed)
       in
       (match read with
        | Error _ as unread -> unread
        | Ok parsed ->
          (match Unix.lstat path with
           | st2 ->
             if st2.Unix.st_kind = Unix.S_REG
                && Float.equal mtime st2.Unix.st_mtime
                && size = st2.Unix.st_size
             then
               Stdlib.Mutex.protect frontmatter_cache_mutex (fun () ->
                 incr frontmatter_cache_clock;
                 let last_accessed = !frontmatter_cache_clock in
                 if (not (Hashtbl.mem frontmatter_cache path))
                    && Hashtbl.length frontmatter_cache >= max_frontmatter_cache_entries
                 then (
                   let oldest =
                     Hashtbl.fold
                       (fun k entry acc ->
                          match acc with
                          | None -> Some (k, entry.last_accessed)
                          | Some (_, min_seq) when entry.last_accessed < min_seq ->
                            Some (k, entry.last_accessed)
                          | Some _ -> acc)
                       frontmatter_cache
                       None
                   in
                   Option.iter (fun (k, _) -> Hashtbl.remove frontmatter_cache k) oldest);
                 Hashtbl.replace
                   frontmatter_cache
                   path
                   { mtime; size; parsed; last_accessed })
           | exception Unix.Unix_error _ -> ());
          Ok parsed))

let index_entries ~base_path =
  list_pages ~base_path
  |> List.filter_map (fun path ->
    let file = Filename.basename path in
    match read_frontmatter_cached path with
    | Error Gone -> None
    | Error (Unopened reason) -> Some (Wiki_journal.Unreadable { file; reason })
    | Ok (Ok fm) ->
      Some
        (Wiki_journal.Page
           { file; title = (fm.title :> string); summary = (fm.summary :> string) })
    | Ok (Error error) ->
      Some
        (Wiki_journal.Unreadable
           { file; reason = frontmatter_error_to_string error }))

let read_index_entries ~base_path =
  match index_entries ~base_path with
  | entries -> Ok entries
  | exception Sys_error detail -> Error detail

(* Handlers in this module return typed
   [Tool_result.result]. Boundary back to [Tool_result.result option] in
   [dispatch] below via [lift]. Two input-rejection helpers
   ([topic_required], [query_required]) share the
   [class_:Workflow_rejection] tag at one place; create and update collect
   what they refuse as one message and hand it to [workflow_err]. I/O failures during
   read/write/promote remain [Runtime_failure]; the "No page
   matching ..." / "No candidate matching ..." not-found cases are
   [Workflow_rejection] because the caller chose the topic. *)

let workflow_err = Tool_result.workflow_err
let runtime_err = Tool_result.runtime_err

let topic_required ~tool_name ~start_time =
  workflow_err ~tool_name ~start_time "topic is required"

let query_required ~tool_name ~start_time =
  workflow_err ~tool_name ~start_time "query is required"

(* A page that did not open may be the one that was asked for, so the answer
   names it. *)
let with_unopened answer unopened =
  match unopened with
  | [] -> answer
  | _ :: _ ->
    sprintf "%s\n\nNot checked:\n%s" answer
      (unopened
       |> List.map (fun (path, reason) ->
         Wiki_journal.render_entry
           (Wiki_journal.Unreadable { file = Filename.basename path; reason }))
       |> String.concat "\n")

(* Free-form wiki content remains opaque text. *)
let text_ok ~tool_name ~start_time body : Tool_result.result =
  Tool_result.ok ~tool_name ~start_time body

(* The four reads below load every page, or look for one by its title across
   them, and score or check the text. Each is one pool job, so a fiber of the
   main domain waits for the answer instead of holding the domain. *)

(* Not a new handler. The signature moved from [args] to [_args] because
   [masc_wiki_list] stopped reading an argument, not because a new action
   appeared. It reads a directory and hands the listing back to its caller; a
   log line here would restate an outcome the caller already holds.
   TEL-OK *)
let handle_list ~tool_name ~start_time ctx _args : Tool_result.result =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  text_ok ~tool_name ~start_time
    (Wiki_journal.render_index (index_entries ~base_path:ctx.base_path))

(* Read page *)
let handle_read ~tool_name ~start_time ctx args : Tool_result.result =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let topic = Json_util.get_string args "topic"
    |> Option.value ~default:"" in
  if String.equal topic "" then topic_required ~tool_name ~start_time
  else begin
    (* Match the query against the filename slug *or* the frontmatter [title].
       [handle_list] surfaces [fm.title] (a human title with spaces/colons/dashes),
       so a keeper that reads back a listed title must resolve here too — matching
       the slug only broke that contract, since none of the title's punctuation
       survives slugification. A page whose header does not read is listed
       by filename, so it resolves by filename and has no title to match. The
       query is lowercased once. Content read for title-matching is cached so
       the chosen file is not read twice. The index shows a page by its file
       name and tells a Keeper to read it by that name with or without [.md],
       so a page with exactly that name wins over a page whose name or title
       only contains the query: [setlist] and [setlist.md] both open
       [setlist.md], not [pm-setlist.md], which sorts first. *)
    let topic_lc = String.lowercase_ascii topic in
    let files = list_pages ~base_path:ctx.base_path in
    let title_matches_cached path =
      match read_frontmatter_cached path with
      | Ok (Ok fm) ->
        String_util.contains_substring (String.lowercase_ascii (fm.title :> string)) topic_lc
      | Ok (Error _) | Error (Gone | Unopened _) -> false
    in
    let is_exact_name path =
      let file_lc = String.lowercase_ascii (Filename.basename path) in
      String.equal file_lc topic_lc || String.equal file_lc (topic_lc ^ ".md")
    in
    let matched =
      match List.find_opt is_exact_name files with
      | Some path -> Some path
      | None ->
        List.find_opt
          (fun path ->
            let base_lc = String.lowercase_ascii (Filename.basename path) in
            String_util.contains_substring base_lc topic_lc || title_matches_cached path)
          files
    in
    match matched with
    | None ->
        let unopened =
          List.filter_map
            (fun path ->
              match read_frontmatter_cached path with
              | Error (Unopened reason) -> Some (path, reason)
              | Error Gone | Ok (Ok _ | Error _) -> None)
            files
        in
        workflow_err ~tool_name ~start_time
          (with_unopened (sprintf "No page matching '%s'" topic) unopened)
    | Some path ->
        (match load_regular_page path with
         | Ok content ->
           let heading =
             match parse_frontmatter content with
             | Ok _ -> Filename.basename path
             | Error error -> describe_unreadable path error
           in
           text_ok ~tool_name ~start_time (sprintf "## %s\n\n%s" heading content)
         | Error detail ->
           runtime_err ~tool_name ~start_time (sprintf "Read error: %s" detail))
  end

let page_path ~base_path page =
  Filename.concat (wiki_root ~base_path) (page ^ ".md")

let today () =
  (* Local, not UTC: the header dates are read by the people and Keepers on
     this machine. *)
  let date = Time_compat.now () |> Unix.localtime in
  Line.of_calendar_date
    ~year:(date.tm_year + 1900)
    ~month:(date.tm_mon + 1)
    ~day:date.tm_mday

(* One lock for the whole wiki directory. Create and update check the file and
   then write it; without the lock two writers both pass the check. The lock
   also holds between processes, for a second server on the same base path. *)
let with_wiki_lock ~tool_name ~start_time ctx f : Tool_result.result =
  let root = wiki_root ~base_path:ctx.base_path in
  let ensure_regular_root () =
    match verify_wiki_root_is_regular_dir ~base_path:ctx.base_path with
    | Error msg -> Error msg
    | Ok `Present -> Ok ()
    | Ok `Missing ->
      (match Fs_compat.mkdir_p root with
       | exception (Eio.Cancel.Cancelled _ as e) -> raise e
       | exception exn -> Error (Tool_error.to_string (Tool_error.of_exn exn))
       | () ->
         (match verify_wiki_root_is_regular_dir ~base_path:ctx.base_path with
          | Ok `Present -> Ok ()
          | Ok `Missing -> Error (root ^ ": wiki directory disappeared after creation")
          | Error msg -> Error msg))
  in
  match ensure_regular_root () with
  | Error msg ->
    runtime_err ~tool_name ~start_time (sprintf "Wiki directory error: %s" msg)
  | Ok () ->
    (match
       File_lock_eio.with_durable_lock ~lock_path:(Filename.concat root ".wiki.lock") f
     with
     | Ok result -> result
     | Error error ->
       runtime_err ~tool_name ~start_time
         (sprintf "Wiki lock error: %s" (File_lock_eio.durable_lock_error_to_string error)))

let page_saves : (string -> unit) Subscriber_list.t = Subscriber_list.create ()

let subscribe_page_saves ~base_path saved =
  let followed = wiki_root ~base_path in
  Subscriber_list.add page_saves (fun root -> if String.equal root followed then saved ())

let announce_page_saved ~base_path ~page ~revision =
  let root = wiki_root ~base_path in
  Subscriber_list.notify page_saves ~name:"wiki page save" (fun tell -> tell root);
  Tui_dataset_event.announce ~dataset:"wiki"
    ~fields:[ "slug", `String page; "revision", `Int revision ]
    ()

(* Page, then one log line, then the index, then the notice, all under the
   wiki lock. The page is already on disk when the log and the index are
   written, so a failure there is reported as one: the caller learns that the
   page changed and which file did not follow. The notice goes out once the
   page is in place, whatever fails after that. *)
let media_refs_of_body ~base_path body =
  let refs, missing =
    Wiki_link.page_media_references body |> Workspace_media.check_references ~base_path
  in
  List.map Agent_core_sha256.to_hex refs, List.map Agent_core_sha256.to_hex missing

(* The World facts the writer says the page now holds, and whose memories the
   writer may read. *)
type settles =
  { fact_ids : string list
  ; reads_keeper : string -> bool
  }

(* Whether an id can be settled is answered for each id after the page is
   saved. Only a list that does not read, or a caller whose rights are not
   known, is refused before it. *)
let settles_arg ~reads_keeper args : (settles option, string) result =
  let open Result.Syntax in
  match args with
  | `Assoc fields ->
    (match List.assoc_opt "settles" fields with
     | None | Some (`Null | `List []) -> Ok None
     | Some _ ->
       let* sent =
         Json_util.json_string_list_member_strict "settles" args
         |> Option.to_result ~none:"settles must be a list of World fact ids"
       in
       let+ reads_keeper =
         reads_keeper ()
         |> Result.map_error (sprintf "settles cannot be used by this caller: %s")
       in
       let fact_ids =
         List.fold_left
           (fun kept id -> if List.mem id kept then kept else id :: kept)
           [] sent
         |> List.rev
       in
       Some { fact_ids; reads_keeper })
  | _ -> Ok None

(* What became of the World facts the page took over, as lines to put after
   what was written. [Error] says that no fact changed. *)
let settle_facts ctx ~page ~revision ~(author : Line.t) = function
  | None -> Ok ""
  | Some { fact_ids; reads_keeper } ->
    (match
       World_memory_settlement.settle ~reads_keeper ~base_path:ctx.base_path
         ~now:(Time_compat.now ())
         ~actor:("wiki:" ^ (author :> string))
         ~page ~revision fact_ids
     with
     | Error error ->
       Error
         (sprintf
            "\nThe page is saved, but the World facts in settles were not changed: %s. Send \
             them again with masc_wiki_update."
            (World_memory_db.error_to_string error))
     | Ok outcomes ->
       let line label wanted =
         match
           List.filter_map
             (fun (id, outcome) -> if outcome = wanted then Some id else None)
             outcomes
         with
         | [] -> ""
         | ids -> sprintf "\n%s: %s" label (String.concat ", " ids)
       in
       Ok
         (line "World facts settled in this page" World_memory_settlement.Settled
          ^ line "World facts that had ended before" World_memory_settlement.Already_ended
          ^ line "No World fact that you may read has this id" World_memory_settlement.Not_found))

let write_page ~tool_name ~start_time ctx ~path ~(content : Wiki_page.rendered) ~body ~action
    ~revision ~page ~(author : Line.t) ~(note : Line.t) ~settles ~written
  : Tool_result.result
  =
  match Fs_compat.save_file_atomic_strict_staged path (content :> string) with
  | Error failure ->
    (match failure.Fs_compat.stage with
     | Fs_compat.After_rename ->
       invalidate_frontmatter_cache path;
       announce_page_saved ~base_path:ctx.base_path ~page ~revision
     | Fs_compat.Before_rename -> ());
    runtime_err ~tool_name ~start_time
      (sprintf "Write error: %s" (Fs_compat.atomic_replace_failure_to_string failure))
  | Ok () ->
    invalidate_frontmatter_cache path;
    let settled = settle_facts ctx ~page ~revision ~author settles in
    let settled_lines =
      match settled with
      | Ok lines | Error lines -> lines
    in
    let wiki_root = wiki_root ~base_path:ctx.base_path in
    let line =
      Wiki_journal.log_line
        ~time:(Time_compat.now () |> Unix.localtime)
        ~action ~revision ~page
        ~author:(author :> string)
        ~note:(note :> string)
    in
    let result =
      (match Wiki_journal.append_log ~wiki_root line with
       | Error message ->
         runtime_err ~tool_name ~start_time
           (sprintf "%s, but its line could not be appended to log.md: %s%s" written message
              settled_lines)
       | Ok () ->
         (match
            Result.bind
              (read_index_entries ~base_path:ctx.base_path)
              (Wiki_journal.write_index ~wiki_root)
          with
          | Error message ->
            runtime_err ~tool_name ~start_time
              (sprintf "%s, but index.md could not be rebuilt: %s%s" written message settled_lines)
          | Ok () ->
            let media_refs, missing_media_refs =
              media_refs_of_body ~base_path:ctx.base_path body
            in
            let message =
              match media_refs, missing_media_refs with
              | [], _ -> written
              | refs, [] ->
                sprintf "%s\nMedia refs (%d): %s" written (List.length refs)
                  (String.concat ", " refs)
              | refs, missing ->
                sprintf
                  "%s\nMedia refs (%d): %s\nWarning: missing media_refs not found in workspace media store: %s"
                  written (List.length refs) (String.concat ", " refs)
                  (String.concat ", " missing)
            in
            let answer =
              match settled with
              | Ok (_ : string) -> text_ok
              | Error (_ : string) -> runtime_err
            in
            let result = answer ~tool_name ~start_time (message ^ settled_lines) in
            match media_refs with
            | [] -> result
            | refs ->
              Tool_result.with_metadata
                (`Assoc
                   [ "media_refs", `List (List.map (fun s -> `String s) refs)
                   ; ( "missing_media_refs"
                     , `List (List.map (fun s -> `String s) missing_media_refs) )
                   ])
                result))
    in
    announce_page_saved ~base_path:ctx.base_path ~page ~revision;
    result

(* A field the schema does not offer but a caller sent anyway. *)
let has_field args name =
  match args with
  | `Assoc fields -> List.mem_assoc name fields
  | _ -> false

(* What the caller is told when a value it sent is not a header value. *)
let line_arg name value =
  Line.of_string value
  |> Result.map_error (function
    | Line.Blank -> sprintf "%s is required" name
    | Line.Spans_lines -> sprintf "%s must be one line" name
    | Line.Outer_whitespace -> sprintf "%s may not start or end with whitespace" name)

(* The caller's name goes into the header as [author] and into the log line.
   [missing] says which of the two a caller with no name cannot be written
   to. *)
let caller_name ctx ~missing =
  Line.of_string ctx.agent_name
  |> Result.map_error (function
    | Line.Blank -> missing
    | Line.Spans_lines -> "the caller's agent name must be one line"
    | Line.Outer_whitespace ->
      "the caller's agent name may not start or end with whitespace")

(* The tag is quoted as written, line breaks included. *)
let bad_tag_message tag problem =
  sprintf "tag \"%s\" cannot be stored: a tag %s" tag
    (match problem with
     | Tag.Not_a_line Line.Blank -> "may not be blank"
     | Tag.Not_a_line Line.Spans_lines -> "may not contain a line break"
     | Tag.Not_a_line Line.Outer_whitespace -> "may not start or end with whitespace"
     | Tag.Has_comma -> "may not contain a comma")

(* [tags] as the caller sent it: [None] when the field is absent. Every item
   has to be a tag. A blank item or one that is not a string is refused, not
   dropped, so a page holds the tags that were sent or the call fails. *)
let tags_arg args : (Tag.t list option, string) result =
  let sent =
    match args with
    | `Assoc fields -> List.assoc_opt "tags" fields
    | _ -> None
  in
  match sent with
  | None -> Ok None
  | Some (`List items) ->
    List.fold_left
      (fun read item ->
         match read, item with
         | (Error _ as refused), _ -> refused
         | Ok tags, `String raw ->
           (match Tag.of_string raw with
            | Ok tag -> Ok (tag :: tags)
            | Error problem -> Error (bad_tag_message raw problem))
         | Ok _, _ -> Error "tags must be a list of strings")
      (Ok []) items
    |> Result.map (fun tags -> Some (List.rev tags))
  | Some _ -> Error "tags must be a list of strings"

(* A field the schema offers as an optional string. Missing and JSON null both
   mean absent; any non-string value is rejected instead of coerced. *)
let raw_optional_string args name =
  match args with
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | None | Some `Null -> Ok None
     | Some (`String value) -> Ok (Some value)
     | Some _ -> Error (sprintf "%s must be a string" name))
  | _ -> Ok None

type body_source =
  | Inline_body of string
  | Artifact_body of
      { sha256 : Agent_core_sha256.t
      ; bytes : string
      }

let body_text_of_source = function
  | Inline_body body -> body
  | Artifact_body { bytes; _ } -> bytes

let preserve_exact_of_source = function
  | Inline_body _ -> false
  | Artifact_body _ -> true

let resolve_body_source ~can_read_artifact_blob ctx args
  : (body_source, [ `Workflow of string | `Runtime of string ]) result
  =
  match raw_optional_string args "body", raw_optional_string args "body_artifact" with
  | Error msg, _ | _, Error msg -> Error (`Workflow msg)
  | Ok (Some _), Ok (Some _) ->
    Error (`Workflow "provide either body or body_artifact, not both")
  | Ok None, Ok None ->
    Error (`Workflow "either body or body_artifact is required")
  | Ok (Some ""), Ok None -> Error (`Workflow "body is required")
  | Ok (Some body), Ok None -> Ok (Inline_body body)
  | Ok None, Ok (Some _) when not can_read_artifact_blob ->
    Error (`Workflow "body_artifact requires an Admin or Keeper credential")
  | Ok None, Ok (Some text) ->
    (match Agent_core_sha256.of_hex text with
     | Error problem ->
       Error
         (`Workflow
            (sprintf "invalid body_artifact digest: %s"
               (Agent_core_sha256.hex_error_to_string problem)))
     | Ok digest ->
       let sha256 = Agent_core_sha256.to_hex digest in
       let store = Tool_blob_store.create ~base_path:ctx.base_path in
       (match Tool_blob_store.fetch_bounded store ~sha256:digest ~max_bytes:max_page_bytes with
        | Ok None -> Error (`Workflow (sprintf "body_artifact %s was not found" sha256))
        | Ok (Some "") -> Error (`Workflow "body_artifact is empty")
        | Ok (Some bytes) ->
          if not (String.is_valid_utf_8 bytes)
          then Error (`Workflow "body_artifact is not valid UTF-8")
          else Ok (Artifact_body { sha256 = digest; bytes })
        | Error (Tool_blob_store.Too_large { actual; maximum; path = _ } as err) ->
          Log.Misc.error
            "wiki body_artifact too large sha256=%s cause=%s"
            sha256
            (Tool_blob_store.fetch_error_to_string err);
          Error
            (`Workflow
               (sprintf "body_artifact %s exceeds %d-byte wiki page limit (%d bytes)"
                  sha256
                  maximum
                  actual))
        | Error
            (( Tool_blob_store.Owned_read_failed _
             | Tool_blob_store.Invalid_max_bytes _
             | Tool_blob_store.Integrity_mismatch _ ) as err) ->
          Log.Misc.error
            "wiki body_artifact read failed sha256=%s cause=%s"
            sha256
            (Tool_blob_store.fetch_error_to_string err);
          Error (`Runtime (sprintf "body_artifact %s could not be read" sha256))))

let log_note_for_body (note : Line.t) = function
  | Inline_body _ -> Ok note
  | Artifact_body { sha256; _ } ->
    let prefix = String.sub (Agent_core_sha256.to_hex sha256) 0 8 in
    let raw = sprintf "%s [body_artifact:%s]" (note :> string) prefix in
    Line.of_string raw
    |> Result.map_error (function
      | Line.Blank -> "note is required"
      | Line.Spans_lines -> "note must be one line"
      | Line.Outer_whitespace -> "note may not start or end with whitespace")

(* A new page names something a reader can read again, and every reference it
   names is there. Whether a reference supports what the page says is for its
   readers. An address is not opened, and a repository is not looked into: this
   workspace may have no copy of it. *)
let check_reference ~base_path (reference : Wiki_sources.reference) =
  match reference with
  | Repo _ | Url _ -> Ok ()
  | Artifact { id; revision } ->
    (match Published_artifact_store.read_latest ~base_path ~id with
     | Ok latest when revision <= latest.revision -> Ok ()
     | Ok latest ->
       Error
         (`Workflow
            (sprintf "source artifact:%s@%d is not published; its latest revision is %d" id
               revision latest.revision))
     | Error (Published_artifact_store.Missing | Invalid _) ->
       Error (`Workflow (sprintf "source artifact:%s@%d is not published" id revision))
     | Error ((Conflict _ | Unavailable _ | Commit_uncertain _) as error) ->
       Error
         (`Runtime
            (sprintf "source artifact:%s@%d could not be read: %s" id revision
               (Published_artifact_store.public_error_message error))))
  | Board post ->
    let post_id = Board_types.Post_id.to_string post in
    (match Board_dispatch.started () with
     | None -> Error (`Runtime (sprintf "source board:%s: the Board is not loaded" post_id))
     | Some (_ : Board_dispatch.board_backend) ->
       (match
          Board_dispatch.read_post_for_evidence
            ~reader:Masc_board_handlers.Board_access.Anonymous ~post_id
        with
        | Ok (_ : Board.post) -> Ok ()
        | Error (Board.Read_invalid_id _ | Read_post_not_found _ | Read_comment_not_found _) ->
          Error
            (`Workflow (sprintf "source board:%s is not a post every reader can read" post_id))
        | Error (Read_source_unavailable _ as unavailable) ->
          Error
            (`Runtime
               (sprintf "source board:%s could not be read: %s" post_id
                  (Board.show_board_error (Board.board_error_of_read_error unavailable))))))

let check_sources ~base_path body =
  let forms () =
    String.concat "\n" (List.map (fun form -> "- " ^ form) Wiki_sources.forms)
  in
  match Wiki_sources.of_body body with
  | { unread = _ :: _ as unread; references = _; hearsay = _ } ->
    Error
      (`Workflow
         (sprintf "these lines under ## Sources do not read:\n%s\nWrite each as one of:\n%s"
            (String.concat "\n" (List.map (fun line -> "- " ^ line) unread))
            (forms ())))
  | { unread = []; references = []; hearsay = _ } ->
    Error
      (`Workflow
         (sprintf
            "a new page needs a ## Sources section with at least one of these lines:\n%s\n\
             What has nothing to read again belongs in keeper_memory_write."
            (forms ())))
  | { unread = []; references = _ :: _ as references; hearsay = _ } ->
    List.fold_left
      (fun checked reference ->
         match checked with
         | Error _ as refused -> refused
         | Ok () -> check_reference ~base_path reference)
      (Ok ()) references

let already_exists page =
  sprintf "page \"%s\" already exists. Read it and call masc_wiki_update to change it." page

(* A page that is there is answered before its sources are, so that a writer
   does not look for sources only to learn it. The look under the wiki lock
   still decides. *)
let resolve_sourced_body ~can_read_artifact_blob ~page ctx args =
  let open Result.Syntax in
  let* body_source = resolve_body_source ~can_read_artifact_blob ctx args in
  let+ () =
    match Unix.lstat (page_path ~base_path:ctx.base_path page) with
    | st when st.Unix.st_kind = Unix.S_REG -> Error (`Workflow (already_exists page))
    | (_ : Unix.stats) | exception Unix.Unix_error _ ->
      check_sources ~base_path:ctx.base_path (body_text_of_source body_source)
  in
  body_source

(* Create page.
   TEL-OK: the change is written to log.md by [write_page] and handed back to
   the caller; a second line here would restate it. *)
let handle_create ~can_read_artifact_blob ~reads_keeper ~tool_name ~start_time ctx args
  : Tool_result.result
  =
  let text name = Json_util.get_string args name |> Option.value ~default:"" in
  let raw_page = text "page" in
  let open Result.Syntax in
  let sent =
    let* page =
      validate_page_name raw_page
      |> Result.map_error (page_name_error_to_string raw_page)
    in
    let* tags = tags_arg args in
    let* title = line_arg "title" (text "title") in
    let* summary = line_arg "summary" (text "summary") in
    (* The reader requires [author]; a page this handler writes must read
       back through it, so a caller with no name is refused here rather than
       leaving a header the wiki then reports as unreadable. *)
    let* author =
      caller_name ctx ~missing:"the caller has no agent name to write as author"
    in
    (* The schema requires [source]. A missing or unknown value is refused,
       never filled in: the frontmatter records what kind of work the writer
       said the page came from, and a default would record a claim nobody
       made. *)
    let* source =
      match Json_util.get_string args "source" with
      | None -> Error "source is required"
      | Some raw ->
        Option.to_result
          ~none:
            (sprintf "Invalid source. Must be one of: %s"
               (String.concat ", " valid_source_strings))
          (source_of_string_opt raw)
    in
    let* settles = settles_arg ~reads_keeper args in
    Ok (page, title, summary, author, source, Option.value tags ~default:[], settles)
  in
  match sent with
  | Error message -> workflow_err ~tool_name ~start_time message
  | Ok (page, title, summary, author, source, tags, settles) ->
    (match resolve_sourced_body ~can_read_artifact_blob ~page ctx args with
     | Error (`Workflow message) -> workflow_err ~tool_name ~start_time message
     | Error (`Runtime message) -> runtime_err ~tool_name ~start_time message
     | Ok body_source ->
       (match log_note_for_body summary body_source with
        | Error message -> workflow_err ~tool_name ~start_time message
        | Ok log_note ->
          let body = body_text_of_source body_source in
          let preserve_exact_body = preserve_exact_of_source body_source in
          with_wiki_lock ~tool_name ~start_time ctx (fun () ->
            let path = page_path ~base_path:ctx.base_path page in
            match Unix.lstat path with
            | st when st.Unix.st_kind = Unix.S_REG ->
              workflow_err ~tool_name ~start_time (already_exists page)
            | _ ->
              runtime_err ~tool_name ~start_time
                (sprintf
                   "Refusing to create page \"%s\": target path exists and is not a \
                    regular file"
                   page)
            | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
              let day = today () in
              (match
                 render_page
                   ~preserve_exact_body
                   { title; summary; source; author; created = day; revision = 1; tags }
                   ~updated:day ~body
               with
               | Error message -> workflow_err ~tool_name ~start_time message
               | Ok content ->
                 write_page ~tool_name ~start_time ctx ~path ~content ~body
                   ~action:Wiki_journal.Created ~revision:1 ~page ~author ~note:log_note
                   ~settles
                   ~written:(sprintf "Created wiki page %s at revision 1: %s" page path))
            | exception Unix.Unix_error (error, operation, _) ->
              runtime_err ~tool_name ~start_time
                (sprintf "Wiki page error: %s: %s" operation (Unix.error_message error)))))

(* A refused update tells the writer where the page is now, so the writer can
   merge into that body and send again without another read. *)
let stale_revision ~tool_name ~start_time ~page ~base_revision ~current_revision ~body =
  Tool_result.make_err ~tool_name ~class_:Tool_result.Workflow_rejection ~start_time
    ~data:
      (`Assoc
         [ "page", `String page
         ; "base_revision", `Int base_revision
         ; "current_revision", `Int current_revision
         ; "body", `String body
         ])
    (sprintf
       "page \"%s\" is at revision %d, not %d. Merge your change into the current \
        body below and call again with base_revision %d.\n\n%s"
       page current_revision base_revision current_revision body)

(* Update page.
   TEL-OK: as [handle_create]; a refused update is returned to the caller with
   the current revision. *)
let handle_update ~can_read_artifact_blob ~reads_keeper ~tool_name ~start_time ctx args
  : Tool_result.result
  =
  let raw_page = Json_util.get_string args "page" |> Option.value ~default:"" in
  let open Result.Syntax in
  (* A title or summary the caller left out keeps the current one. One that
     was sent has to be a header value. *)
  let kept_or_new name =
    match Json_util.get_string args name with
    | None -> Ok None
    | Some value ->
      (match Line.of_string value with
       | Ok line -> Ok (Some line)
       | Error Line.Blank ->
         Error (sprintf "%s may not be empty; omit it to keep the current one" name)
       | Error (Line.Spans_lines | Line.Outer_whitespace) ->
         Result.map Option.some (line_arg name value))
  in
  let sent =
    let* page =
      validate_page_name raw_page
      |> Result.map_error (page_name_error_to_string raw_page)
    in
    let* base_revision =
      Option.to_result ~none:"base_revision is required"
        (Json_util.get_int args "base_revision")
    in
    let* note =
      line_arg "note" (Json_util.get_string args "note" |> Option.value ~default:"")
    in
    (* The log line names who made the change. *)
    let* editor =
      caller_name ctx ~missing:"the caller has no agent name to write in the log"
    in
    (* [source] says what kind of work the page first came from. *)
    let* () =
      if has_field args "source" then Error "source cannot change on update" else Ok ()
    in
    let* new_title = kept_or_new "title" in
    let* new_summary = kept_or_new "summary" in
    let* new_tags = tags_arg args in
    let* settles = settles_arg ~reads_keeper args in
    Ok (page, base_revision, note, editor, new_title, new_summary, new_tags, settles)
  in
  match sent with
  | Error message -> workflow_err ~tool_name ~start_time message
  | Ok (page, base_revision, note, editor, new_title, new_summary, new_tags, settles) ->
    (match resolve_body_source ~can_read_artifact_blob ctx args with
     | Error (`Workflow message) -> workflow_err ~tool_name ~start_time message
     | Error (`Runtime message) -> runtime_err ~tool_name ~start_time message
     | Ok body_source ->
       (match log_note_for_body note body_source with
        | Error message -> workflow_err ~tool_name ~start_time message
        | Ok log_note ->
          let body = body_text_of_source body_source in
          let preserve_exact_body = preserve_exact_of_source body_source in
          with_wiki_lock ~tool_name ~start_time ctx (fun () ->
            let path = page_path ~base_path:ctx.base_path page in
            match Unix.lstat path with
            | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
              workflow_err ~tool_name ~start_time
                (sprintf "No page named \"%s\". Create it with masc_wiki_create." page)
            | exception Unix.Unix_error (error, operation, _) ->
              runtime_err ~tool_name ~start_time
                (sprintf "Read error: %s: %s" operation (Unix.error_message error))
            | st when st.Unix.st_kind <> Unix.S_REG ->
              runtime_err ~tool_name ~start_time
                (sprintf
                   "Read error: wiki page \"%s\" is not a regular file (symlinks are \
                    rejected)"
                   page)
            | _ ->
              match load_regular_page path with
              | Error detail ->
                runtime_err ~tool_name ~start_time (sprintf "Read error: %s" detail)
              | Ok content ->
                (match parse_frontmatter content with
                 | Error error ->
                   workflow_err ~tool_name ~start_time
                     (sprintf
                        "page \"%s\" cannot be updated: its header does not read (%s)"
                        page
                        (frontmatter_error_to_string error))
                 | Ok current when current.revision <> base_revision ->
                   stale_revision ~tool_name ~start_time ~page ~base_revision
                     ~current_revision:current.revision ~body:(page_body content)
                 | Ok current ->
                   let revision = current.revision + 1 in
                   (match
                      render_page
                        ~preserve_exact_body
                        { current with
                          title = Option.value new_title ~default:current.title
                        ; summary = Option.value new_summary ~default:current.summary
                        ; revision
                        ; tags = Option.value new_tags ~default:current.tags
                        }
                        ~updated:(today ()) ~body
                    with
                    | Error message -> workflow_err ~tool_name ~start_time message
                    | Ok content ->
                      write_page ~tool_name ~start_time ctx ~path ~content ~body
                        ~action:Wiki_journal.Updated ~revision ~page ~author:editor
                        ~note:log_note ~settles
                        ~written:
                          (sprintf "Updated wiki page %s to revision %d" page revision))))))

(* Search pages. Each page goes to the ranking with the line that lists it. A
   page whose header does not read has no fields to choose from: it is read
   whole and listed by file name. *)
let handle_search ~tool_name ~start_time ctx args : Tool_result.result =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let query = Json_util.get_string args "query"
    |> Option.value ~default:"" |> String.trim in
  if String.equal query "" then query_required ~tool_name ~start_time
  else begin
    let docs = list_pages ~base_path:ctx.base_path in
    let read = List.map (fun path -> path, read_page path) docs in
    let pages = List.filter_map (fun (path, read) ->
      match read with
      | Ok content ->
        Some
          (match parse_frontmatter content with
           | Ok fm ->
             ( sprintf "- **%s** %s" (fm.title :> string) (Filename.basename path)
             , Wiki_rank.search_text fm ~body:(page_body content) )
           | Error error ->
             ( sprintf "- %s" (describe_unreadable path error), content ))
      | Error (Gone | Unopened _) -> None
    ) read in
    let unopened = List.filter_map (fun (path, read) ->
      match read with
      | Error (Unopened reason) -> Some (path, reason)
      | Error Gone | Ok _ -> None
    ) read in
    let answer =
      match Wiki_rank.rank_matches ~query pages with
      | [] -> sprintf "No pages matching '%s'" query
      | matches ->
        let lines = List.map (fun (line, _, _) -> line) matches in
        sprintf "## Search Results (%d)\n\n%s"
          (List.length lines) (String.concat "\n" lines)
    in
    text_ok ~tool_name ~start_time (with_unopened answer unopened)
  end

(* The nodes the lint reads: one per page file [list_pages] names, a readable
   page with its links and sources, or the file and the reason its header does
   not read. The same listing and the same header parser the other handlers
   use, so the lint cannot disagree with them about what a page is. A file that
   vanishes between the listing and the read is left out, as in
   [index_entries]. Nothing is written and no lock is taken. *)
let lint_nodes ~base_path =
  list_pages ~base_path
  |> List.filter_map (fun path ->
    let file = Filename.basename path in
    match read_page path with
    | Error Gone -> None
    | Error (Unopened reason) -> Some (Wiki_graph.Unreadable { file; reason })
    | Ok content ->
      (match parse_frontmatter content with
       | Ok frontmatter ->
         let body = page_body content in
         Some
           (Wiki_graph.Readable
              { page = Filename.chop_suffix file ".md"
              ; links = Wiki_link.extract body
              ; embeds = Wiki_link.extract_embeds body
              ; sources = Wiki_sources.of_body body
              ; revision = frontmatter.revision
              })
       | Error error ->
         Some
           (Wiki_graph.Unreadable { file; reason = frontmatter_error_to_string error })))

(* [log.md] read for the lint. A wiki that has never been written has no log
   yet, and that is an empty log, not a failure to read. A log that is there
   but cannot be read (including a symlink) is an error, not an empty log:
   "nothing is wrong" and "nothing could be read" must stay different answers.
   The one parser in the runtime is {!Wiki_log}, so the lint and any later
   consumer read the same words the same way. *)
let max_log_lint_bytes = 32 * 1024 * 1024

let lint_log ~base_path =
  match verify_wiki_root_is_regular_dir ~base_path with
  | Ok `Missing -> Ok Wiki_log.empty
  | Error msg -> Error (Printf.sprintf "wiki directory could not be read: %s" msg)
  | Ok `Present ->
    let path = Filename.concat (wiki_root ~base_path) Wiki_journal.log_file in
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok Wiki_log.empty
    | exception Unix.Unix_error (error, operation, _) ->
      Error
        (Printf.sprintf "log.md exists but could not be read: %s: %s"
           operation (Unix.error_message error))
    | st when st.Unix.st_kind <> Unix.S_REG ->
      Error "log.md exists but could not be read: not a regular file"
    | _ ->
      (match open_regular_page_fd ~max_bytes:max_log_lint_bytes path with
       | Error message ->
         Error (Printf.sprintf "log.md exists but could not be read: %s" message)
       | Ok (fd, _) ->
         let read_res =
           try read_fd_bounded ~max_bytes:max_log_lint_bytes fd with
           | Sys_error detail -> Error detail
           | Unix.Unix_error (error, operation, _) ->
             Error (Printf.sprintf "%s: %s" operation (Unix.error_message error))
         in
         (match read_res with
          | Error message ->
            Error (Printf.sprintf "log.md exists but could not be read: %s" message)
          | Ok content -> Ok (Wiki_log.parse ~minute_time:Wiki_log_clock.local_minute content)))

let handle_lint ~tool_name ~start_time ctx args : Tool_result.result =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  (* A value of the wrong type is refused, not read as "not given": a limit
     of "20" would otherwise be the default and a kind of 5 no filter. *)
  let typed name ~expected ~pick =
    match args with
    | `Assoc fields ->
      (match List.assoc_opt name fields with
       | None | Some `Null -> Ok None
       | Some value ->
         (match pick value with
          | Some picked -> Ok (Some picked)
          | None -> Error (Printf.sprintf "%s must be %s" name expected)))
    | _ -> Ok None
  in
  let string_arg name =
    typed name ~expected:"a string" ~pick:(function `String s -> Some s | _ -> None)
  in
  let open Result.Syntax in
  let request =
    let* page = string_arg "page" in
    let* kind = string_arg "kind" in
    let* limit =
      typed "limit" ~expected:"a whole number" ~pick:(function `Int n -> Some n | _ -> None)
    in
    let* cursor = string_arg "cursor" in
    Ok { Wiki_lint_report.page; kind; limit; cursor }
  in
  match request with
  | Error message -> workflow_err ~tool_name ~start_time message
  | Ok request ->
  let page_checked =
    match request.page with
    | None -> Ok ()
    | Some page ->
      validate_page_name page |> Result.map ignore
      |> Result.map_error (page_name_error_to_string page)
  in
  match page_checked with
  | Error message -> workflow_err ~tool_name ~start_time message
  | Ok () ->
    (* Read the log first, then the pages: the writer puts the page on disk
       first and appends the log line after ("Page, then one log line, then the
       index"), so a log read that happens first can never record a revision
       the page read afterwards has not reached. The other order would report
       a revision_log_gap for a write that completed in between. *)
    (match lint_log ~base_path:ctx.base_path with
     | Error message -> runtime_err ~tool_name ~start_time message
     | Ok log ->
       let nodes = lint_nodes ~base_path:ctx.base_path in
       let pages_unreadable =
         List.length
           (List.filter
              (function
                | Wiki_graph.Unreadable _ -> true
                | Wiki_graph.Readable _ -> false)
              nodes)
       in
       let media_exists = Workspace_media.exists ~base_path:ctx.base_path in
       let artifact_exists id =
         Published_artifact_store.exists ~base_path:ctx.base_path ~id
         |> Result.map_error Published_artifact_store.error_message
       in
       let findings =
         Wiki_lint.run ~media_exists ~artifact_exists (Wiki_graph.of_nodes nodes) ~log
       in
       (match
          Wiki_lint_report.render
            ~pages_total:(List.length nodes)
            ~pages_unreadable
            ~log
            ~findings
            request
        with
        | Error problem ->
          workflow_err ~tool_name ~start_time (Wiki_lint_report.problem_to_string problem)
        | Ok json -> text_ok ~tool_name ~start_time (Yojson.Safe.to_string json)))

(* Boundary projection. Handlers are typed; the dispatch ABI is
   [Tool_result.result option], which the external callers
   (mcp_server_eio_execute, keeper_tag_dispatch) consume. *)
(* The name is resolved against the same [definitions] list registration walks,
   and the operation is matched, so an operation added to
   [Tool_schemas_wiki] is a compile error here rather than an advertised
   name with no route. *)
let find_operation name =
  List.find_opt
    (fun (definition : Tool_schemas_wiki.definition) ->
      String.equal definition.schema.name name)
    Tool_schemas_wiki.definitions
  |> Option.map (fun (definition : Tool_schemas_wiki.definition) ->
       definition.operation)

let rights_unknown () = Error "whose memories it may read is not known"

let dispatch ?(can_read_artifact_blob = false) ?(reads_keeper = rights_unknown) ctx ~name ~args
  : Tool_result.result option
  =
  let start = Tool_timing.start () in
  let lift r = Some r in
  try match find_operation name with
  | None -> None
  | Some Tool_schemas_wiki.List_pages ->
    lift (handle_list ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_wiki.Read_page ->
    lift (handle_read ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_wiki.Create_page ->
    lift
      (handle_create ~can_read_artifact_blob ~reads_keeper ~tool_name:name ~start_time:start ctx
         args)
  | Some Tool_schemas_wiki.Update_page ->
    lift
      (handle_update ~can_read_artifact_blob ~reads_keeper ~tool_name:name ~start_time:start ctx
         args)
  | Some Tool_schemas_wiki.Search_pages ->
    lift (handle_search ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_wiki.Lint_pages ->
    lift (handle_lint ~tool_name:name ~start_time:start ctx args)
  with Sys_error detail ->
    Some (runtime_err ~tool_name:name ~start_time:start detail)

(* ================================================================ *)
(* Tool_spec registration                                           *)
(* ================================================================ *)

let () =
  List.iter
    (fun (definition : Tool_schemas_wiki.definition) ->
      let s = definition.schema in
      Tool_spec.register
        (Tool_spec.create
           ~name:s.name
           ~description:s.description
           ~module_tag:Tool_dispatch.Mod_wiki
           ~input_schema:s.input_schema
           ~handler_binding:Tag_dispatch
           ~is_read_only:definition.read_only
           ()))
    Tool_schemas_wiki.definitions

let schemas = Tool_schemas_wiki.schemas
