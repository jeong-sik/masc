(** See [keeper_operator_note.mli]. *)

type delivery = Shared_types.Operator_note.delivery =
  | Pending
  | Consumed of
      { at : float
      ; turn : int
      }

type note = Shared_types.Operator_note.t =
  { note_id : string option
  ; text : string
  ; created_at : float
  ; created_by : string
  ; delivery : delivery
  }

type write_error =
  | Unknown_keeper of string
  | Empty_text
  | Missing_author
  | Too_large of
      { bytes : int
      ; max_bytes : int
      }
  | Write_failed of string

type read_error =
  | Read_unknown_keeper of string
  | No_note
  | Malformed of string
  | Unavailable

type admission_error =
  | Read_failed of read_error
  | Assembly_mismatch
  | Already_consumed
  | Replaced
  | Invalid_turn
  | Stamp_unconfirmed

let write_error_to_string = function
  | Unknown_keeper keeper -> Printf.sprintf "invalid keeper name: %s" keeper
  | Empty_text -> "an operator note needs text"
  | Missing_author -> "an operator note needs an identified author"
  | Too_large { bytes; max_bytes } ->
    Printf.sprintf
      "operator note is %d bytes; the cap is %d. It is rejected rather than \
       truncated because a truncated instruction is a different instruction."
      bytes
      max_bytes
  | Write_failed detail -> Printf.sprintf "operator note write failed: %s" detail
;;

let read_error_to_string = function
  | Read_unknown_keeper keeper -> Printf.sprintf "invalid keeper name: %s" keeper
  | No_note -> "this keeper has no operator note"
  | Unavailable -> "operator note could not be read"
  | Malformed detail -> Printf.sprintf "operator note could not be decoded: %s" detail
;;

let admission_error_to_string = function
  | Read_failed e -> read_error_to_string e
  | Assembly_mismatch -> "the assembled operator note does not match the pending note"
  | Already_consumed -> "another request already consumed the operator note"
  | Replaced -> "the operator note changed during request assembly"
  | Invalid_turn -> "invalid operator note turn"
  | Stamp_unconfirmed -> "operator note stamp unconfirmed, check the stored note before retrying"
;;

let filename = "pending-note.json"

let path_for config keeper =
  let keeper_dir =
    Filename.dirname (Keeper_types_support.keeper_raw_trace_dir config keeper)
  in
  Filename.concat keeper_dir filename
;;

let to_json = Shared_types.Operator_note.to_json
let of_json = Shared_types.Operator_note.of_json

let save path note =
  Fs_compat.save_file_atomic_strict path (Yojson.Safe.to_string (to_json note))
;;

(* Both writers lock the same sidecar across processes. The note itself
   is atomically replaced and cannot serve as the lock inode. *)
let with_note_file ~on_failure config keeper f =
  let path = path_for config keeper in
  try
    Fs_compat.mkdir_p (Filename.dirname path);
    File_lock_eio.with_lock path (fun () -> f path)
  with
  | Sys_error _ | Unix.Unix_error _ | Eio.Io _ | File_lock_eio.Flock_timeout _ ->
    Error on_failure
;;

let write ~config ~keeper ~text ~created_by =
  if not (Keeper_config.validate_name keeper)
  then Error (Unknown_keeper keeper)
  else if String.equal (String.trim text) ""
  then Error Empty_text
  else if String.equal (String.trim created_by) ""
  then Error Missing_author
  else (
    let bytes = String.length text in
    let cap = Shared_types.Operator_note.max_bytes in
    if bytes > cap
    then Error (Too_large { bytes; max_bytes = cap })
    else (
      let note =
        { note_id = Some (Random_id.uuid_v7 ())
        ; text
        ; created_at = Time_compat.now ()
        ; created_by
        ; delivery = Pending
        }
      in
      let on_failure = Write_failed "save unconfirmed, check the stored note before retrying" in
      with_note_file ~on_failure config keeper (fun path ->
        match save path note with
        | Ok () -> Ok note
        | Error _ -> Error on_failure)))
;;

let read ~config ~keeper =
  if not (Keeper_config.validate_name keeper)
  then Error (Read_unknown_keeper keeper)
  else (
    match Fs_compat.load_file_opt (path_for config keeper) with
    | exception (Sys_error _ | Unix.Unix_error _ | Eio.Io _) -> Error Unavailable
    | None -> Error No_note
    | Some contents ->
      (match Yojson.Safe.from_string contents with
       | json ->
         (match of_json json with
          | Ok note -> Ok note
          | Error message -> Error (Malformed message))
       | exception Yojson.Json_error _ -> Error (Malformed "invalid JSON")))
;;

let pending ~config ~keeper =
  match read ~config ~keeper with
  | Ok ({ delivery = Pending; _ } as note) -> Ok (Some note)
  | Ok { delivery = Consumed _; _ } | Error No_note -> Ok None
  | Error ((Read_unknown_keeper _ | Malformed _ | Unavailable) as e) -> Error e
;;

let mark_consumed ~config ~keeper ~note ~absolute_turn =
  if not (Keeper_config.validate_name keeper)
  then Error (Read_failed (Read_unknown_keeper keeper))
  else
    match Shared_types.Json_safe_integer.of_json (`Int absolute_turn) with
    | Error _ -> Error Invalid_turn
    | Ok turn when turn < 0 -> Error Invalid_turn
    | Ok turn ->
      with_note_file ~on_failure:Stamp_unconfirmed config keeper (fun path ->
        match read ~config ~keeper with
        | Error error -> Error (Read_failed error)
        | Ok { delivery = Consumed _; _ } -> Error Already_consumed
        | Ok ({ delivery = Pending; _ } as stored) ->
          if Option.equal String.equal stored.note_id note.note_id
             && String.equal stored.text note.text
             && String.equal stored.created_by note.created_by
             && Float.equal stored.created_at note.created_at
          then (
            let delivery = Consumed { at = Time_compat.now (); turn } in
            match save path { stored with delivery } with
            | Ok () -> Ok ()
            | Error _ -> Error Stamp_unconfirmed)
          else Error Replaced)
;;

let render note =
  match String.trim note.text with
  | "" -> None
  | text ->
    Some
      (Printf.sprintf
         "--- Operator Note ---\n\
          Left by %s for this turn only. It is not stored as memory and will not \
          appear again.\n\
          %s"
         note.created_by
         text)
;;

let admit_request ~config ~keeper ~note ~blocks ~absolute_turn =
  let rendered =
    List.filter_map
      (fun (id, text) ->
        if Prompt_block_id.equal id Prompt_block_id.Operator_note then Some text else None)
      blocks
  in
  match note, rendered with
  | None, [] -> Ok ()
  | Some ({ delivery = Pending; _ } as note), [block]
    when Option.equal String.equal (render note) (Some block) ->
    mark_consumed ~config ~keeper ~note ~absolute_turn
  | Some { delivery = Pending | Consumed _; _ }, _ | None, _ :: _ -> Error Assembly_mismatch
;;
