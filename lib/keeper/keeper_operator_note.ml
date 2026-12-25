(** See [keeper_operator_note.mli]. *)

type delivery =
  | Pending
  | Consumed of
      { at : float
      ; turn : int
      }

type note =
  { text : string
  ; created_at : float
  ; created_by : string
  ; delivery : delivery
  }

type write_error =
  | Unknown_keeper of string
  | Empty_text
  | Too_large of
      { bytes : int
      ; max_bytes : int
      }
  | Write_failed of string

type read_error =
  | Read_unknown_keeper of string
  | No_note
  | Malformed of string

let write_error_to_string = function
  | Unknown_keeper keeper -> Printf.sprintf "invalid keeper name: %s" keeper
  | Empty_text -> "an operator note needs text"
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
  | Malformed detail -> Printf.sprintf "operator note could not be decoded: %s" detail
;;

let filename = "pending-note.json"

let path_for config keeper =
  let keeper_dir =
    Filename.dirname (Keeper_types_support.keeper_raw_trace_dir config keeper)
  in
  Filename.concat keeper_dir filename
;;

(* A note is one instruction for one turn. The cap is a constant rather than a
   knob because nothing has asked to tune it, and an operator who needs more
   than this is describing standing context, which belongs in the keeper's
   instructions or in memory rather than in a note that expires next turn. *)
let max_note_bytes = 4 * 1024
let max_bytes () = max_note_bytes

let to_json note =
  let consumed_at, consumed_turn =
    match note.delivery with
    | Pending -> `Null, `Null
    | Consumed { at; turn } -> `Float at, `Int turn
  in
  `Assoc
    [ "text", `String note.text
    ; "created_at", `Float note.created_at
    ; "created_by", `String note.created_by
    ; "consumed_at", consumed_at
    ; "consumed_turn", consumed_turn
    ]
;;

(* A stamp that cannot be read is not a note that was never delivered: read
   that way, the note would reach a second turn. *)
let delivery_of_fields fields =
  match List.assoc_opt "consumed_at" fields, List.assoc_opt "consumed_turn" fields with
  | Some `Null, Some `Null -> Ok Pending
  | Some (`Float at), Some (`Int turn) -> Ok (Consumed { at; turn })
  | _ -> Error "note consumed_at/consumed_turn must be both null or a time and a turn"
;;

let of_json = function
  | `Assoc fields ->
    (match
       ( List.assoc_opt "text" fields
       , List.assoc_opt "created_at" fields
       , List.assoc_opt "created_by" fields )
     with
     | Some (`String text), Some (`Float created_at), Some (`String created_by) ->
       Result.map
         (fun delivery -> { text; created_at; created_by; delivery })
         (delivery_of_fields fields)
     | _ -> Error "note is missing text/created_at/created_by")
  | _ -> Error "note is not a JSON object"
;;

let save config keeper note =
  let path = path_for config keeper in
  try
    Fs_compat.mkdir_p (Filename.dirname path);
    Fs_compat.save_file_atomic path (Yojson.Safe.to_string (to_json note))
  with
  | Eio.Cancel.Cancelled _ as error -> raise error
  | exn -> Error (Printexc.to_string exn)
;;

(* Saving a note and stamping one are single steps against each other. Without
   that a note saved while the stamp is written would be overwritten by the
   stamped copy of the note before it. *)
let with_note_file config keeper f = File_lock_eio.with_mutex (path_for config keeper) f

let write ~config ~keeper ~text ~created_by =
  if not (Keeper_config.validate_name keeper)
  then Error (Unknown_keeper keeper)
  else if String.equal (String.trim text) ""
  then Error Empty_text
  else (
    let bytes = String.length text in
    let cap = max_bytes () in
    if bytes > cap
    then Error (Too_large { bytes; max_bytes = cap })
    else (
      let note = { text; created_at = Time_compat.now (); created_by; delivery = Pending } in
      match with_note_file config keeper (fun () -> save config keeper note) with
      | Ok () -> Ok note
      | Error detail -> Error (Write_failed detail)))
;;

let read ~config ~keeper =
  if not (Keeper_config.validate_name keeper)
  then Error (Read_unknown_keeper keeper)
  else (
    match Fs_compat.load_file_opt (path_for config keeper) with
    | None -> Error No_note
    | Some contents ->
      (match Yojson.Safe.from_string contents with
       | json ->
         (match of_json json with
          | Ok note -> Ok note
          | Error message -> Error (Malformed message))
       | exception Yojson.Json_error message -> Error (Malformed message)))
;;

(* A consumed note stays on disk as the delivery record. Rendering it again
   would make a one-turn instruction a standing one, which is the shape this
   store exists to avoid. *)
let pending ~config ~keeper =
  match read ~config ~keeper with
  | Ok ({ delivery = Pending; _ } as note) -> Some note
  | Ok { delivery = Consumed _; _ }
  | Error (Read_unknown_keeper _ | No_note | Malformed _) -> None
;;

let mark_consumed ~config ~keeper ~note ~absolute_turn =
  with_note_file config keeper (fun () ->
    match read ~config ~keeper with
    (* Nothing to stamp is the ordinary case; anything else means the note is
       there and unreadable, which the save arm below already reports. *)
    | Error No_note -> ()
    | Error ((Read_unknown_keeper _ | Malformed _) as err) ->
      Log.Keeper.warn
        ~keeper_name:keeper
        "operator note consumption stamp skipped: %s"
        (read_error_to_string err)
    | Ok ({ delivery = Pending; _ } as stored)
      when String.equal stored.text note.text
           && Float.equal stored.created_at note.created_at ->
      let consumed = Consumed { at = Time_compat.now (); turn = absolute_turn } in
      (match save config keeper { stored with delivery = consumed } with
       | Ok () -> ()
       | Error detail ->
         Log.Keeper.warn
           ~keeper_name:keeper
           "operator note consumption stamp failed: %s"
           detail)
    (* The operator saved another note after [note] was rendered. This request
       does not carry it, so it stays for the next one. *)
    | Ok { delivery = Pending | Consumed _; _ } -> ())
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
