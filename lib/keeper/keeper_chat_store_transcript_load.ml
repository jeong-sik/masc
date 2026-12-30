open Keeper_chat_types
open Keeper_chat_store_paths
open Keeper_chat_store_redaction
open Keeper_chat_store_line_decode
open Keeper_chat_store_history_window
open Keeper_chat_store_transcript_rows

let purge_transcript = Keeper_chat_store_transcript_index.purge_indexed_transcript

(* One read of a transcript is one job on a worker. It takes in up to the whole
   file, tens of megabytes of it, decodes every row and masks its text, and the
   masking patterns are the ones of the domain that asks for them
   ([Keeper_secret_redaction]). *)
let on_worker ~name read = Domain_pool_ref.submit_cpu_or_inline ~name read

let unread ~path detail =
  report_persistence_read_drop ~reason:Read_drop_reason.Entry_load_error ~path ~detail;
  Error detail
;;

(* ── From the end back ─────────────────────────────────────────────────
   What a wake asks of a transcript lies at its end. On 2026-12-23 the row a
   Keeper had last acknowledged was at most 0.8 MB back, in 41 files of up to
   80 MB, and each wake read and parsed such a file whole. The largest of the
   18 with no acknowledged row was 1.4 MB. *)

type transcript =
  { path : string
  ; first_row : string
  ; rows_end : int
  ; redaction : Keeper_secret_redaction.t
  }

(* Rows are about 1 KB, so one locked read takes a few hundred KB. *)
let rows_per_read = 256

let open_transcript ~base_dir ~keeper_name =
  on_worker ~name:__FUNCTION__ @@ fun () ->
  let path = chat_path ~base_dir ~keeper_name in
  match
    Fs_compat.read_private_jsonl_window_locked_result path ~from:0 ~max_rows:1
      ~previous_row_wanted:No_previous_row
  with
  | Private_file_succeeded window
  | Private_file_succeeded_with_cleanup_failure { value = window; cleanup_failure = _ } ->
    (match window with
     | Fs_compat.Private_jsonl_window.Window_missing | Window_present { rows = ""; _ } -> Ok None
     | Window_present { rows = first_row; rows_end; _ } ->
       let redaction = redaction_for ~base_dir ~keeper_name in
       Ok (Some { path; first_row; rows_end; redaction }))
  | Private_file_failed error
  | Private_file_failed_with_cleanup_failure { error; cleanup_failure = _ } ->
    unread ~path (Fs_compat.Private_jsonl_rows.error_to_string error)
;;

let continues transcript ~earlier =
  String.equal earlier.path transcript.path
  && String.equal earlier.first_row transcript.first_row
  && earlier.rows_end <= transcript.rows_end
  && Keeper_secret_redaction.same_policy earlier.redaction transcript.redaction
;;

let fold_back ?from ?on_unreadable { path; first_row; rows_end; redaction } ~init ~f =
  let decode ~at row = at, parse_transcript_row ~path ~redaction row in
  let step acc (at, message) =
    match message with
    | `Blank -> Private_jsonl_scan.Continue acc
    | `Unreadable ->
      (match on_unreadable with
       | None -> Private_jsonl_scan.Continue acc
       | Some handle -> handle acc ~at)
    | `Message message -> f acc ~at message
  in
  match
    Private_jsonl_scan.fold_back_decoded ?from path ~prefix:first_row ~row_end:rows_end
      ~rows_per_read ~decode ~init ~f:step
  with
  | Ok folded -> Ok folded
  | Error error -> unread ~path (Private_jsonl_scan.error_to_string error)
;;

let find_back ~base_dir ~keeper_name pick =
  let open Result.Syntax in
  let* transcript = open_transcript ~base_dir ~keeper_name in
  match transcript with
  | None -> Ok None
  | Some transcript ->
    let+ folded =
      fold_back transcript ~init:() ~f:(fun () ~at:_ message ->
        match pick message with
        | None -> Private_jsonl_scan.Continue ()
        | Some found -> Private_jsonl_scan.Stop found)
    in
    (match folded with
     | Private_jsonl_scan.Reached_end () -> None
     | Private_jsonl_scan.Stopped found -> Some found)
;;

(* ── Every row ── *)

let load_all_or_read_error ~base_dir ~keeper_name =
  on_worker ~name:__FUNCTION__ @@ fun () ->
  let path = chat_path ~base_dir ~keeper_name in
  match Fs_compat.read_private_jsonl_rows_locked_result path with
  | Private_file_succeeded rows
  | Private_file_succeeded_with_cleanup_failure { value = rows; cleanup_failure = _ } ->
    (match rows with
     | Fs_compat.Private_jsonl_rows.Rows_missing -> Ok []
     | Rows_present { rows; rows_end = _; end_offset = _ } ->
       Ok (parse_transcript_rows ~path ~redaction:(redaction_for ~base_dir ~keeper_name) rows))
  | Private_file_failed error
  | Private_file_failed_with_cleanup_failure { error; cleanup_failure = _ } ->
    unread ~path (Fs_compat.Private_jsonl_rows.error_to_string error)
;;

let load_all ~base_dir ~keeper_name =
  match load_all_or_read_error ~base_dir ~keeper_name with
  | Ok messages -> messages
  (* The dropped read is reported. *)
  | Error (_ : string) -> []
;;

let parse_complete_rows ~path ~redaction ~parse_rows = function
  | Fs_compat.Private_jsonl_rows.Rows_missing -> Ok []
  | Rows_present { rows; rows_end; end_offset } ->
    if rows_end < end_offset
    then
      Error
        { location = path
        ; cause =
            Unreadable_file
              (Printf.sprintf
                 "%s incomplete chat tail: complete rows end at byte %d, file ends at byte %d"
                 path
                 rows_end
                 end_offset)
        }
    else parse_rows ~path ~redaction rows

let load_all_using ~base_dir ~keeper_name ~parse_rows =
  on_worker ~name:__FUNCTION__ @@ fun () ->
  let path = chat_path ~base_dir ~keeper_name in
  let redaction = redaction_for ~base_dir ~keeper_name in
  match Fs_compat.read_private_jsonl_rows_locked_result path with
  | Private_file_succeeded rows
  | Private_file_succeeded_with_cleanup_failure { value = rows; _ } ->
    parse_complete_rows ~path ~redaction ~parse_rows rows
  | Private_file_failed error
  | Private_file_failed_with_cleanup_failure { error; cleanup_failure = _ } ->
    Error
      { location = path
      ; cause =
          Unreadable_file (Fs_compat.Private_jsonl_rows.error_to_string error)
      }

let load_captured_result ~select ~base_dir ~keeper_name =
  load_all_using ~base_dir ~keeper_name ~parse_rows:(parse_transcript_captures_result ~select)

let load_with_source ~name ~parse_rows ~base_dir ~keeper_name =
  on_worker ~name @@ fun () ->
  let open Result.Syntax in
  let path = chat_path ~base_dir ~keeper_name in
  let redaction = redaction_for ~base_dir ~keeper_name in
  match Fs_compat.read_private_jsonl_rows_with_source_locked_result path with
  | Private_file_succeeded (rows, source)
  | Private_file_succeeded_with_cleanup_failure { value = rows, source; _ } ->
    let+ captured =
      parse_complete_rows ~path ~redaction ~parse_rows rows
    in
    captured, Option.map Keeper_chat_history_page.source_of_stats source
  | Private_file_failed error
  | Private_file_failed_with_cleanup_failure { error; _ } ->
    let detail =
      match error with
      | Fs_compat.Private_jsonl_fold.Read_error cause ->
        Fs_compat.Private_jsonl_rows.error_to_string cause
      | Snapshot_changed -> "chat source changed while reading its rows"
    in
    Error { location = path; cause = Unreadable_file detail }

let load_captured_with_source_result ~select ~base_dir ~keeper_name =
  load_with_source ~name:__FUNCTION__ ~parse_rows:(parse_transcript_captures_result ~select)
    ~base_dir ~keeper_name

let load_for_audit ~base_dir ~keeper_name =
  let open Result.Syntax in
  let first = ref None in
  let on_invalid error = if Option.is_none !first then first := Some error.location in
  let+ messages, source =
    load_with_source ~name:__FUNCTION__ ~parse_rows:(parse_audit_rows ~on_invalid)
      ~base_dir ~keeper_name in
  let gap = match !first, source with
    | Some location, Some source -> Some (location, Keeper_chat_history_page.source_fingerprint source)
    | None, _ | Some _, None -> None in
  messages, gap

let load_all_result ~base_dir ~keeper_name =
  load_all_using ~base_dir ~keeper_name ~parse_rows:parse_transcript_rows_result

type history_page =
  { history_messages : chat_message list
  ; next_cursor : Keeper_chat_history_page.cursor option
  }

let load_selected_result ~select ~base_dir ~keeper_name =
  on_worker ~name:__FUNCTION__ @@ fun () ->
  let open Result.Syntax in
  let path = chat_path ~base_dir ~keeper_name in
  (* All complete rows inside the existing byte window participate in the
     role-based selection. Taking only 400 physical rows would let a tool-heavy
     tail erase the conversation again. The reader still reads at most 4 MiB. *)
  let* page = Keeper_chat_history_page.read ~path ~owner:keeper_name
      ~max_rows:max_int () in
  let redaction = redaction_for ~base_dir ~keeper_name in
  let push, finish = history_window ~window_history:max_history
      ~window_secondary:(max_total_lines - max_history) in
  let* () =
    List.fold_left (fun state (row : Keeper_chat_history_page.row) ->
      let* () = state in
      match parse_transcript_row_strict ~path ~redaction ~position:(Byte_offset row.offset) row.line with
      | `Blank -> Ok ()
      | `Message message -> if select ~at:row.offset message then push message; Ok ()
      | `Unreadable err ->
        Error (Keeper_chat_history_page.Invalid_row { offset = row.offset; detail = strict_decode_error_to_string err }))
      (Ok ()) page.rows
  in
  Ok (fst (finish ()))

let load_result ~base_dir ~keeper_name =
  load_selected_result ~select:(fun ~at:(_ : int) (_ : chat_message) -> true) ~base_dir
    ~keeper_name

(* The messages of a page, each with the byte its row starts at. *)
let placed_messages_result ~base_dir ~keeper_name
    (page : Keeper_chat_history_page.page) =
  on_worker ~name:__FUNCTION__ @@ fun () ->
  let open Result.Syntax in
  let path = chat_path ~base_dir ~keeper_name in
  let redaction = redaction_for ~base_dir ~keeper_name in
  let* messages_rev =
    List.fold_left (fun state (row : Keeper_chat_history_page.row) ->
      let* messages = state in
      match parse_transcript_row_strict ~path ~redaction ~position:(Byte_offset row.offset) row.line with
      | `Blank -> Ok messages
      | `Message message -> Ok ((row.offset, message) :: messages)
      | `Unreadable err -> Error (Keeper_chat_history_page.Invalid_row { offset = row.offset; detail = strict_decode_error_to_string err }))
      (Ok []) page.rows
  in
  Ok (List.rev messages_rev)

let project_history_page_result ~base_dir ~keeper_name
    (page : Keeper_chat_history_page.page) =
  let open Result.Syntax in
  let* placed = placed_messages_result ~base_dir ~keeper_name page in
  Ok { history_messages = List.map snd placed; next_cursor = page.next_cursor }

let is_unaddressed_broadcast (message : chat_message) =
  match message.surface, message.mentions with
  | Some Surface_ref.Broadcast, [] -> true
  | Some Surface_ref.Broadcast, _ :: _ -> false
  | Some (Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Slack _
         | Surface_ref.Webhook _ | Surface_ref.Agent | Surface_ref.Gate _), _
  | None, _ -> false

let read_history_page ~base_dir ~keeper_name ?cursor
      ?(max_total = max_total_lines) () =
  Keeper_chat_history_page.read ~path:(chat_path ~base_dir ~keeper_name)
    ~owner:keeper_name ?cursor
    ~max_rows:(max 1 (min max_total max_total_lines)) ()

let load_history_page_result ~base_dir ~keeper_name ?cursor ?max_total () =
  on_worker ~name:__FUNCTION__ @@ fun () ->
  let open Result.Syntax in
  let* page = read_history_page ~base_dir ~keeper_name ?cursor ?max_total () in
  project_history_page_result ~base_dir ~keeper_name page

let load_placed_page_result ~base_dir ~keeper_name ?cursor ?max_total () =
  on_worker ~name:__FUNCTION__ @@ fun () ->
  let open Result.Syntax in
  let* page = read_history_page ~base_dir ~keeper_name ?cursor ?max_total () in
  let* placed = placed_messages_result ~base_dir ~keeper_name page in
  Ok (placed, page.next_cursor)
