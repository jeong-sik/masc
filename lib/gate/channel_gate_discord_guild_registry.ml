type row_error =
  | Not_json of string
  | Not_object
  | Missing_field of string
  | Unexpected_field of string
  | Not_string of string
  | Blank_field of string
  | Non_canonical_field of string

type error =
  | Read_failed of { path : string; detail : string }
  | Row_invalid of { path : string; line : int; error : row_error }
  | Append_failed of { path : string; detail : string }

let row_error_to_string = function
  | Not_json detail -> Printf.sprintf "not JSON: %s" detail
  | Not_object -> "expected an object"
  | Missing_field field -> Printf.sprintf "missing field %S" field
  | Unexpected_field field -> Printf.sprintf "unknown or repeated field %S" field
  | Not_string field -> Printf.sprintf "field %S must be a string" field
  | Blank_field field -> Printf.sprintf "field %S must not be blank" field
  | Non_canonical_field field ->
    Printf.sprintf "field %S must not have whitespace around it" field
;;

let error_to_string = function
  | Read_failed { path; detail } ->
    Printf.sprintf "Discord channel guild registry %s could not be read: %s" path detail
  | Row_invalid { path; line; error } ->
    Printf.sprintf
      "Discord channel guild registry %s line %d: %s; repair or remove the cache to \
       resume on the next registry access"
      path
      line
      (row_error_to_string error)
  | Append_failed { path; detail } ->
    Printf.sprintf "Discord channel guild registry %s could not be written: %s" path detail
;;

let filename = "channel_guilds.jsonl"
let channel_field = "channel_id"
let guild_field = "guild_id"
let ( let* ) = Result.bind

(* ── Row format ───────────────────────────────────────────────── *)

let canonical_string fields name =
  match List.assoc_opt name fields with
  | None -> Error (Missing_field name)
  | Some (`String value) ->
    let trimmed = String.trim value in
    if String.equal trimmed ""
    then Error (Blank_field name)
    else if not (String.equal trimmed value)
    then Error (Non_canonical_field name)
    else Ok value
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    Error (Not_string name)
;;

let exact_fields fields =
  let rec check seen = function
    | [] -> Ok ()
    | (name, _) :: rest ->
      if (String.equal name channel_field || String.equal name guild_field)
         && not (List.mem name seen)
      then check (name :: seen) rest
      else Error (Unexpected_field name)
  in
  check [] fields
;;

let decode_row text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error detail -> Error (Not_json detail)
  | `Assoc fields ->
    let* () = exact_fields fields in
    let* channel_id = canonical_string fields channel_field in
    let* guild_id = canonical_string fields guild_field in
    Ok (channel_id, guild_id)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error Not_object
;;

let encode_row ~channel_id ~guild_id =
  Yojson.Safe.to_string
    (`Assoc [ channel_field, `String channel_id; guild_field, `String guild_id ])
  ^ "\n"
;;

(* [rows] ends in a newline, so the text after the last one is empty. Bytes of
   an append that never finished are not part of [rows]. *)
let lines_of rows =
  match List.rev (String.split_on_char '\n' rows) with
  | "" :: lines -> List.rev lines
  | _ :: _ as lines -> List.rev lines
  | [] -> []
;;

(* ── File access ──────────────────────────────────────────────── *)

let unix_detail code fn arg =
  Printf.sprintf "%s %s: %s" fn arg (Unix.error_message code)
;;

let read_rows path =
  try
    match Fs_compat.read_private_jsonl_rows_locked_result path with
    | Fs_compat.Private_file_succeeded rows -> Ok rows
    | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = rows; cleanup_failure } ->
      Log.Gate.error
        "channel guild registry read succeeded with descriptor settlement failure \
         path=%s: %s"
        path
        (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
      Ok rows
    | Fs_compat.Private_file_failed error
    | Fs_compat.Private_file_failed_with_cleanup_failure { error; _ } ->
      Error (Fs_compat.Private_jsonl_rows.error_to_string error)
  with
  | Sys_error detail -> Error detail
  | Unix.Unix_error (code, fn, arg) -> Error (unix_detail code fn arg)
;;

let decode_rows ~path rows =
  let table = Hashtbl.create 64 in
  let rec loop line = function
    | [] -> Ok table
    | text :: rest ->
      (match decode_row text with
       | Error error -> Error (Row_invalid { path; line; error })
       | Ok (channel_id, guild_id) ->
         Hashtbl.replace table channel_id guild_id;
         loop (line + 1) rest)
  in
  loop 1 (lines_of rows)
;;

(* One transaction, so one fsync, however many relations a guild's channel list
   brought. *)
let append_rows path relations =
  let failed detail = Error (Append_failed { path; detail }) in
  let text =
    String.concat
      ""
      (List.map (fun (channel_id, guild_id) -> encode_row ~channel_id ~guild_id) relations)
  in
  try
    match Fs_compat.append_private_jsonl_durable_locked_result path text with
    | Fs_compat.Private_file_succeeded () -> Ok ()
    | Fs_compat.Private_file_succeeded_with_cleanup_failure { cleanup_failure; _ } ->
      Log.Gate.error
        "channel guild registry append succeeded with descriptor settlement failure \
         path=%s: %s"
        path
        (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
      Ok ()
    | Fs_compat.Private_file_failed error ->
      failed (Fs_compat.private_jsonl_append_error_to_string error)
    | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
      failed
        (Printf.sprintf
           "%s; cleanup: %s"
           (Fs_compat.private_jsonl_append_error_to_string error)
           (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure))
  with
  | Sys_error detail -> failed detail
  | Unix.Unix_error (code, fn, arg) -> failed (unix_detail code fn arg)
;;

(* ── Registry ─────────────────────────────────────────────────── *)

(* [rows] combines the first successful load with every relation observed
   since the first access. [unwritten] tracks observations still to be written.
   A load error blocks appends and triggers another read on the next access. *)
type entry =
  { rows : (string, string) Hashtbl.t
  ; mutable load_error : error option
  ; unwritten : (string, unit) Hashtbl.t
  ; mutable write_error : error option
  }

type t =
  { path : unit -> string
  ; entries : (string, entry) Hashtbl.t
  ; lock : Cross_context_mutex.t
  }

let create ~path = { path; entries = Hashtbl.create 2; lock = Cross_context_mutex.create () }

let load_rows path =
  match read_rows path with
  | Error detail -> Error (Read_failed { path; detail })
  | Ok Fs_compat.Private_jsonl_rows.Rows_missing -> Ok (Hashtbl.create 64)
  | Ok (Fs_compat.Private_jsonl_rows.Rows_present { rows; _ }) -> decode_rows ~path rows
;;

let load_entry path =
  let entry rows load_error =
    { rows; load_error; unwritten = Hashtbl.create 8; write_error = None }
  in
  match load_rows path with
  | Ok rows -> entry rows None
  | Error error -> entry (Hashtbl.create 64) (Some error)
;;

(* Callers hold [t.lock] across the read and update, so the first successful
   load and any later appends see the same cache state. *)
let entry_for t path =
  match Hashtbl.find_opt t.entries path with
  | Some ({ load_error = None; _ } as entry) -> entry
  | Some ({ load_error = Some _; _ } as entry) ->
    (match load_rows path with
     | Error error -> entry.load_error <- Some error
     | Ok rows ->
       (* Live observations take precedence over rows from the repaired file.
          A matching row already satisfies its pending write. *)
       Hashtbl.iter
         (fun channel_id guild_id ->
            match Hashtbl.find_opt entry.rows channel_id with
            | None -> Hashtbl.add entry.rows channel_id guild_id
            | Some observed_guild ->
              if String.equal observed_guild guild_id
              then Hashtbl.remove entry.unwritten channel_id)
         rows;
       entry.load_error <- None);
    entry
  | None ->
    let entry = load_entry path in
    Hashtbl.add t.entries path entry;
    entry
;;

let is_on_file entry (channel_id, guild_id) =
  (match Hashtbl.find_opt entry.rows channel_id with
   | Some known -> String.equal known guild_id
   | None -> false)
  && not (Hashtbl.mem entry.unwritten channel_id)
;;

(* The last relation named for a channel is the one that counts. *)
let last_per_channel relations =
  let seen = Hashtbl.create 16 in
  List.filter
    (fun (channel_id, _) ->
       if Hashtbl.mem seen channel_id
       then false
       else (
         Hashtbl.add seen channel_id ();
         true))
    (List.rev relations)
  |> List.rev
;;

let register_all t relations =
  let relations =
    List.filter_map
      (fun (channel_id, guild_id) ->
         let channel_id = String.trim channel_id in
         let guild_id = String.trim guild_id in
         if String.equal channel_id "" || String.equal guild_id ""
         then None
         else Some (channel_id, guild_id))
      relations
    |> last_per_channel
  in
  match relations with
  | [] -> Ok ()
  | _ :: _ ->
    (* Check, table update and append are one step: a cancellation between
       them would leave a line the table does not know, or the reverse. *)
    Cross_context_mutex.with_durable_lock t.lock (fun () ->
      let path = t.path () in
      let entry = entry_for t path in
      match List.filter (fun relation -> not (is_on_file entry relation)) relations with
      | [] -> Ok ()
      | to_write ->
        (* Marked before the write, so an exception that escapes it leaves the
           relation to be written the next time it is named. *)
        List.iter
          (fun (channel_id, guild_id) ->
             Hashtbl.replace entry.rows channel_id guild_id;
             Hashtbl.replace entry.unwritten channel_id ())
          to_write;
        (match entry.load_error with
         | Some error -> Error error
         | None ->
           (match append_rows path to_write with
            | Ok () ->
              List.iter (fun (channel_id, _) -> Hashtbl.remove entry.unwritten channel_id) to_write;
              if Hashtbl.length entry.unwritten = 0 then entry.write_error <- None;
              Ok ()
            | Error error ->
              entry.write_error <- Some error;
              Error error)))
;;

let register t ~channel_id ~guild_id = register_all t [ channel_id, guild_id ]

let register_guild t ~guild_id ~channel_ids =
  register_all t (List.map (fun channel_id -> channel_id, guild_id) channel_ids)
;;

let find t ~channel_id =
  let channel_id = String.trim channel_id in
  if String.equal channel_id ""
  then None
  else
    Cross_context_mutex.with_lock t.lock (fun () ->
      Hashtbl.find_opt (entry_for t (t.path ())).rows channel_id)
;;

let fault t =
  Cross_context_mutex.with_lock t.lock (fun () ->
    let entry = entry_for t (t.path ()) in
    match entry.load_error with
    | Some _ as error -> error
    | None -> entry.write_error)
;;
