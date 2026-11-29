(** Keeper_memory_recall — history/tail JSONL reading for memory surfaces.
    This is the typed file-reading substrate those surfaces share. *)

(* Whether the final returned line was newline-terminated in the file.
   [Partial_last_line] means an append was in flight when the read happened,
   which is the difference between a truncated write and real corruption at
   the tail of an append-only log. *)
type tail_completion =
  | Complete
  | Partial_last_line

type tail_lines = {
  lines : string list;
  completion : tail_completion;
  from_file_start : bool;
}

(* Typed Result entry point.  Distinguishes "no memory"
   ([Ok []] for missing file or zero-line request) from "IO/parse fault"
   ([Error class]).  The catch-all classifies the exception through the
   closed sum {!Keeper_memory_recall_exn_class.t} so the caller can
   branch on a bounded label instead of a free-form string. *)
let tail_chunk_bytes = 64 * 1024

(* The last lines of an open file. *)
let tail_lines_of_fd fd ~max_bytes ~max_lines =
  let file_len = (Unix.LargeFile.fstat fd).Unix.LargeFile.st_size in
  let min_start =
    if max_bytes <= 0
    then 0L
    else Int64.max 0L (Int64.sub file_len (Int64.of_int max_bytes))
  in
  let chunk_size = tail_chunk_bytes in
  let pos = ref file_len in
  let chunks = ref [] in
  let newline_count = ref 0 in
  let count_newlines s =
    String.iter (fun ch -> if ch = '\n' then incr newline_count) s
  in
  while Int64.compare !pos min_start > 0 && !newline_count <= max_lines do
    let available = Int64.sub !pos min_start in
    let read_len =
      Int64.to_int (Int64.min (Int64.of_int chunk_size) available)
    in
    let start = Int64.sub !pos (Int64.of_int read_len) in
    ignore (Unix.LargeFile.lseek fd start Unix.SEEK_SET);
    let buf = Bytes.create read_len in
    let rec read_exact offset remaining =
      if remaining <= 0 then offset
      else
        let n = Unix.read fd buf offset remaining in
        if n = 0 then offset else read_exact (offset + n) (remaining - n)
    in
    let bytes_read = read_exact 0 read_len in
    let chunk = Bytes.sub_string buf 0 bytes_read in
    count_newlines chunk;
    chunks := chunk :: !chunks;
    pos := start
  done;
  let content = String.concat "" !chunks in
  (* The pieces between the newlines of what was read. A read that did not
     reach the file's first byte may have cut its first piece, so that piece
     goes. Blank lines are passed over only after that: passed over first, a
     blank cut piece would leave the whole line behind it to be dropped in
     its place. *)
  let pieces = String.split_on_char '\n' content in
  let pieces = if Int64.compare !pos 0L > 0 then List.drop 1 pieces else pieces in
  let lines = List.filter (fun piece -> String.trim piece <> "") pieces in
  (* The read always ends at end-of-file, so the last byte of
     [content] tells whether the final line was terminated. A file
     whose last line is still being appended has no trailing
     newline yet. The symmetric case at the other end -- a first
     piece cut by the [max_bytes] window -- is already handled above
     by dropping it when [!pos > 0]. *)
  let completion =
    if String.length content > 0
       && content.[String.length content - 1] = '\n'
    then Complete
    else Partial_last_line
  in
  let n = List.length lines in
  let from_file_start = Int64.equal !pos 0L && n <= max_lines in
  let lines =
    if n <= max_lines then lines
    else
      let drop = n - max_lines in
      List.filteri (fun i _ -> i >= drop) lines
  in
  { lines; completion; from_file_start }

type tail_of_file =
  | No_file
  | Tail of tail_lines

(* One read of the last lines of [path], opened, read and closed as one
   job. The open does not wait: a blocking open of a FIFO waits for a writer
   that may never come, and it would wait on the calling fiber's domain. A
   path that is not a regular file is refused, not read. Under Eio, with the
   filesystem installed ({!Fs_compat.set_fs}), the job runs on a system
   thread, so a history file that is large or slow does not hold that domain
   either. *)
let read_tail_of_file path ~max_bytes ~max_lines :
    (tail_of_file, Keeper_memory_recall_exn_class.t) result =
  try
    match
      Fs_compat.with_regular_file_opt path (fun fd ->
          tail_lines_of_fd fd ~max_bytes ~max_lines)
    with
    | Ok None -> Ok No_file
    | Ok (Some tail) -> Ok (Tail tail)
    | Error error ->
      (* The closed sum has one class for every read fault. The reason is in
         the log line, so "not a regular file" and "cannot be read" can be
         told apart there. *)
      Log.Keeper.warn "history tail not read: %s: %s" path
        (Fs_compat.regular_file_read_error_to_string error);
      Error Keeper_memory_recall_exn_class.Io_error
  with
  | (Sys_error _ | Unix.Unix_error _ | End_of_file) as exn ->
      Error (Keeper_memory_recall_exn_class.classify exn)

let read_file_tail_lines_with_completion path ~max_bytes ~max_lines :
    (tail_lines, Keeper_memory_recall_exn_class.t) result =
  if max_lines <= 0
  then Ok { lines = []; completion = Complete; from_file_start = false }
  else
    match read_tail_of_file path ~max_bytes ~max_lines with
    | Ok No_file -> Ok { lines = []; completion = Complete; from_file_start = true }
    | Ok (Tail tail) -> Ok tail
    | Error class_ -> Error class_

(* The completion flag matters to exactly one caller (the decision-log reader,
   which must tell an in-flight append from corruption). Everyone else keeps
   the original shape through this wrapper, so there is one implementation
   rather than two readers to keep in step. *)
let read_file_tail_lines_result path ~max_bytes ~max_lines :
    (string list, Keeper_memory_recall_exn_class.t) result =
  Result.map
    (fun { lines; _ } -> lines)
    (read_file_tail_lines_with_completion path ~max_bytes ~max_lines)

let record_memory_recall_read_error ~site path exn_class =
  let exn_label = Keeper_memory_recall_exn_class.to_label exn_class in
  Log.Keeper.warn
    "%s: dropping history read of %s: <error class=%s>"
    site path exn_label;
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string MemoryRecallReadErrors)
    ~labels:[ ("exception_class", exn_label) ]
    ()
;;

let user_message_text (message : Agent_core.Types.message) =
  match message.role, message.origin with
  | Agent_core.Types.User, Conversation ->
    let content = String.trim (Agent_core.Types.text_of_message message) in
    if content = "" then None else Some content
  | (Agent_core.Types.System | Assistant | Tool), _
  | User, (System_context | Historical_system_context | Recovery_instruction
          | Tool_result_followup | Agent_instruction | Outside_context) -> None
;;

let user_messages_newest_first (msgs : Agent_core.Types.message list) : string list =
  List.rev msgs |> List.filter_map user_message_text
;;

let load_history_user_messages_result ~path ~limit ~accept =
  let unreadable_rows = ref 0 in
  let matches = ref [] in
  let remaining = ref limit in
  let record_unreadable exn_class detail =
    incr unreadable_rows;
    Log.Keeper.warn "load_history_user_messages: skipping line in %s: %s" path detail;
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string MemoryRecallHistorySwallowedExceptions)
      ~labels:[ "exception_class", Keeper_memory_recall_exn_class.to_label exn_class ]
      ()
  in
  let user_message = function
    | Dated_jsonl.Malformed_json { detail; _ } ->
      record_unreadable Keeper_memory_recall_exn_class.Yojson_parse_error detail;
      None
    | Dated_jsonl.Parsed json ->
      (try
         let role = Json_util.get_string json "role" in
         let internal =
           match
             Option.bind (Json_util.get_string json "source")
               Keeper_types_support.history_source_of_string
           with
           | Some source -> Keeper_types_support.is_internal_history_source source
           | None -> false
         in
         if role = Some "user" && not internal
         then
           Keeper_context_core.message_of_json json |> user_message_text
         else None
       with
       | Invalid_argument detail ->
         record_unreadable Keeper_memory_recall_exn_class.Type_error detail;
         None
       | (Yojson.Safe.Util.Type_error _ | Failure _) as exn ->
         record_unreadable (Keeper_memory_recall_exn_class.classify exn)
           (Printexc.to_string exn);
         None)
  in
  let read_result =
    if limit <= 0 then Ok None
    else
      try
        let exists =
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            match Unix.lstat path with
            | _ -> true
            | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false)
        in
        if not exists then Ok None
        else
          match
            Dated_jsonl.find_latest_entry_in_file_result path (fun entry ->
              match user_message entry with
              | Some content when accept content ->
                matches := content :: !matches;
                decr remaining;
                if !remaining = 0 then Some () else None
              | Some _ | None -> None)
          with
          | Ok _ as result -> result
          | Error error ->
            Log.Keeper.warn "history search: %s" (Dated_jsonl.read_error_to_string error);
            Error Keeper_memory_recall_exn_class.Io_error
      with
      | (Sys_error _ | Unix.Unix_error _ | End_of_file) as exn ->
        Error (Keeper_memory_recall_exn_class.classify exn)
  in
  let result =
    match read_result with
    | Ok _ -> Ok (List.rev !matches)
    | Error exn_class ->
      record_memory_recall_read_error ~site:"load_history_user_messages_result" path exn_class;
      Error exn_class
  in
  result, !unreadable_rows
;;
