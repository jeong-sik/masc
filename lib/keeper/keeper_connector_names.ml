(* Names for what a connector brings in -- people and places -- kept across
   restarts. Live connector answers always win; this store only recalls a name
   seen before when the current event has none. Person and channel id spaces
   remain separate through [scope]. *)

let sanitize_name name =
  Workspace_utils_backend_setup.sanitize_namespace_segment name
;;

type scope =
  | Person
  | Slack_guest
  | Channel
  | Server
  | Role

let scope_segment = function
  | Person -> "people"
  | Slack_guest -> "guest-people"
  | Channel -> "channels"
  | Server -> "servers"
  | Role -> "roles"
;;

let dirname = Masc_entry.(name Connector_names)

let names_dir base_dir =
  Filename.concat
    (Common.masc_dir_from_base_path ~base_path:base_dir)
    dirname
;;

let names_path ~base_dir ~connector ~scope =
  Filename.concat
    (names_dir base_dir)
    (sanitize_name connector ^ "-" ^ scope_segment scope ^ ".jsonl")
;;

let persistence_surface = "connector_names"

let report_read_drop ~reason ~path ~detail =
  Safe_ops.report_persistence_read_drop_counted
    ~surface:persistence_surface
    ~reason
    ~path
    ~detail
;;

let parse_row ~file_path line =
  try
    match Yojson.Safe.from_string line with
    | `Assoc fields ->
      (match List.assoc_opt "id" fields, List.assoc_opt "name" fields with
       | Some (`String id), Some (`String name) -> Some (id, name)
       | _ ->
         report_read_drop
           ~reason:Read_drop_reason.Invalid_payload
           ~path:file_path
           ~detail:"row has no id/name pair";
         None)
    | _ ->
      report_read_drop
        ~reason:Read_drop_reason.Invalid_payload
        ~path:file_path
        ~detail:"row is not a JSON object";
      None
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    report_read_drop
      ~reason:Read_drop_reason.Json_syntax_error
      ~path:file_path
      ~detail:(Printexc.to_string exn);
    None
;;

(* Each scoped connector directory is loaded once per process. Without this
   cache every missing live name rescans the append history, and repeated live
   answers append the same row forever. The lock also serializes shared
   connector writers.

   [remember] holds the lock across the directory creation and the append, and
   the first use of a file holds it across the read of that file. [Fs_compat]
   runs both on a worker thread, so the calling fiber suspends with the lock
   held, and the fibers of a domain share one thread. A [Stdlib.Mutex] held
   across that suspension raises [Sys_error "Mutex.lock: Resource deadlock
   avoided"] for the next fiber that locks it instead of making it wait. The
   cross-context lock makes a fiber wait cooperatively, and system threads and
   other domains still block on the underlying mutex. [remember] takes the
   durable variant, because the check of the known name, the append and the
   table update must not be split by a cancellation: the file would then hold
   a row the table does not know, and the next [remember] of that name would
   append it again. *)
let directories : (string, (string, string) Hashtbl.t) Hashtbl.t =
  Hashtbl.create 8
;;

let sorted_directories : (string, (string * string) list) Hashtbl.t =
  Hashtbl.create 8
;;

let directories_lock = Cross_context_mutex.create ()

let vs16 = Uchar.of_int 0xFE0F
let vs15 = Uchar.of_int 0xFE0E
let zwj = Uchar.of_int 0x200D

let skip_ansi_escape text offset =
  let len = String.length text in
  if offset + 1 >= len || text.[offset] <> '\x1b' then offset + 1
  else
    match text.[offset + 1] with
    | '[' ->
      let rec scan i =
        if i >= len then len
        else
          let b = Char.code text.[i] in
          if b >= 0x40 && b <= 0x7E then i + 1
          else if b >= 0x20 && b <= 0x3F then scan (i + 1)
          else i
      in
      scan (offset + 2)
    | ']' | '_' ->
      let rec scan i =
        if i >= len then len
        else if text.[i] = '\x07' then i + 1
        else if text.[i] = '\x1b' && i + 1 < len && text.[i + 1] = '\\' then i + 2
        else scan (i + 1)
      in
      scan (offset + 2)
    | _ -> offset + 1
;;

let continues_pictograph scalar =
  Uchar.equal scalar vs15
  || Uchar.equal scalar vs16
  || Uucp.Emoji.is_emoji_modifier scalar
;;

let opens_pictograph text offset =
  if offset >= String.length text then false
  else
    let decoded = String.get_utf_8_uchar text offset in
    Uchar.utf_decode_is_valid decoded
    && Uucp.Emoji.is_extended_pictographic (Uchar.utf_decode_uchar decoded)
;;

let keeps_selector ~base scalar =
  (Uchar.equal scalar vs15 || Uchar.equal scalar vs16)
  && Uucp.Emoji.is_emoji base
  && not (Uucp.Emoji.is_emoji_presentation base)
;;

let sanitize_display_name text =
  let len = String.length text in
  let buf = Buffer.create len in
  let rec walk offset ~after_pictograph ~base =
    if offset < len then
      let byte = Char.code text.[offset] in
      if byte = 0x1B then
        walk (skip_ansi_escape text offset) ~after_pictograph:false ~base:None
      else if byte < 0x20 || byte = 0x7F then
        walk (offset + 1) ~after_pictograph:false ~base:None
      else if byte < 0x80 then (
        Buffer.add_char buf text.[offset];
        walk (offset + 1) ~after_pictograph:false ~base:(Some (Uchar.of_int byte)))
      else
        let decoded = String.get_utf_8_uchar text offset in
        let step = Int.max 1 (Uchar.utf_decode_length decoded) in
        if not (Uchar.utf_decode_is_valid decoded) then
          walk (offset + step) ~after_pictograph:false ~base:None
        else
          let scalar = Uchar.utf_decode_uchar decoded in
          let code = Uchar.to_int scalar in
          if (code >= 0x80 && code <= 0x9F) || code = 0x2028 || code = 0x2029 then
            walk (offset + step) ~after_pictograph:false ~base:None
          else if (code >= 0xAC00 && code <= 0xD7A3) || (code >= 0x4E00 && code <= 0x9FFF) then (
            Buffer.add_substring buf text offset step;
            walk (offset + step) ~after_pictograph:false ~base:(Some scalar))
          else
            let is_ignorable = Uucp.Gen.is_default_ignorable scalar in
            let joins_pictographs =
              Uchar.equal scalar zwj
              && after_pictograph
              && opens_pictograph text (offset + step)
            in
            let selects_base =
              Uucp.Gen.is_variation_selector scalar
              &&
              match base with
              | Some b -> keeps_selector ~base:b scalar
              | None -> false
            in
            if is_ignorable && not (joins_pictographs || selects_base) then
              walk (offset + step) ~after_pictograph:false ~base:None
            else (
              Buffer.add_substring buf text offset step;
              let next_base = if not is_ignorable then Some scalar else None in
              let next_pic =
                if Uucp.Emoji.is_extended_pictographic scalar then true
                else if continues_pictograph scalar || joins_pictographs then after_pictograph
                else false
              in
              walk (offset + step) ~after_pictograph:next_pic ~base:next_base)
  in
  walk 0 ~after_pictograph:false ~base:None;
  let cleaned = String.trim (Buffer.contents buf) in
  if String.equal cleaned "" then None else Some cleaned
;;

let load_directory file_path =
  let directory = Hashtbl.create 32 in
  if Sys.file_exists file_path
  then (
    try
      Fs_compat.load_file file_path
      |> String.split_on_char '\n'
      |> List.iter (fun line ->
        if String.trim line <> ""
        then
          match parse_row ~file_path line with
          | Some (id, name) -> Hashtbl.replace directory id name
          | None -> ())
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Sys_error detail ->
      report_read_drop
        ~reason:Read_drop_reason.Entry_load_error
        ~path:file_path
        ~detail);
  directory
;;

let directory_for_path file_path =
  match Hashtbl.find_opt directories file_path with
  | Some directory -> directory
  | None ->
    let directory = load_directory file_path in
    Hashtbl.add directories file_path directory;
    directory
;;

(* Records every new or changed name of one connector scope with a single
   append, and announces the connector once when any row was written. A
   directory sync hands a whole page here, so the page is one change. *)
let remember_many ~base_dir ~connector ~scope entries =
  let entries =
    List.filter_map
      (fun (id, name) ->
         let id = String.trim id in
         let name = String.trim name in
         if String.equal id "" || String.equal name "" then None else Some (id, name))
      entries
  in
  let written =
    Cross_context_mutex.with_durable_lock directories_lock (fun () ->
      let file_path = names_path ~base_dir ~connector ~scope in
      let directory = directory_for_path file_path in
      let fresh =
        List.filter
          (fun (id, name) ->
             match Hashtbl.find_opt directory id with
             | Some known -> not (String.equal known name)
             | None -> true)
          entries
      in
      match fresh with
      | [] -> false
      | _ :: _ ->
        (match
           ignore (Keeper_fs.ensure_dir (names_dir base_dir));
           let row (id, name) =
             Yojson.Safe.to_string
               (`Assoc
                 [ "id", `String id
                 ; "name", `String name
                 ; "ts", `Float (Time_compat.now ())
                 ])
             ^ "\n"
           in
           Fs_compat.append_lines file_path (String.concat "" (List.map row fresh));
           List.iter (fun (id, name) -> Hashtbl.replace directory id name) fresh;
           Hashtbl.remove sorted_directories file_path
         with
         | () -> true
         | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
         | exception exn ->
           Log.Keeper.warn "connector_names: append failed for %s/%s: %s"
             (sanitize_name connector)
             (scope_segment scope)
             (Printexc.to_string exn);
           false))
  in
  if written then Gate_connector_announce.changed ~connector_id:connector
;;

let remember ~base_dir ~connector ~scope ~(id : string) ~(name : string) () =
  remember_many ~base_dir ~connector ~scope [ id, name ]
;;

let recall ~base_dir ~connector ~scope ~(id : string) =
  let id = String.trim id in
  if String.equal id ""
  then None
  else
    Cross_context_mutex.with_lock directories_lock (fun () ->
      let file_path = names_path ~base_dir ~connector ~scope in
      directory_for_path file_path |> fun directory -> Hashtbl.find_opt directory id)
;;

(* Slack ids are workspace-local. A channel uses the installation team,
   a person their own team, which may differ on Slack Connect. Keep the
   same pair encoding in the two separate directories and their cursors. *)
let slack_key ~team_id id =
  let present id = not (String.equal id "") && String.equal id (String.trim id) in
  if present team_id && present id then
    Some (Yojson.Safe.to_string (`List [ `String team_id; `String id ]))
  else None
;;

let remember_slack_channels ~base_dir ~team_id channels =
  List.filter_map
    (fun (channel_id, name) ->
      Option.bind (slack_key ~team_id channel_id) (fun key ->
        Option.map (fun name -> key, name) (sanitize_display_name name)))
    channels
  |> remember_many ~base_dir ~connector:Gate_connector_announce.slack ~scope:Channel
;;

let recall_slack_channel ~base_dir ~team_id ~channel_id =
  Option.bind team_id (fun team_id ->
    Option.bind (slack_key ~team_id channel_id) (fun id ->
      Option.bind (recall ~base_dir ~connector:Gate_connector_announce.slack ~scope:Channel ~id)
        sanitize_display_name))
;;

let slack_person_name ~base_dir ~team_id ~user_id live =
  let connector = Gate_connector_announce.slack in
  let live = Option.bind live sanitize_display_name in
  match Option.bind team_id (fun team_id -> slack_key ~team_id user_id), live with
  | None, _ -> live
  | Some id, Some name ->
    remember ~base_dir ~connector ~scope:Person ~id ~name ();
    live
  | Some id, None ->
    Option.bind (recall ~base_dir ~connector ~scope:Person ~id) sanitize_display_name
;;

let entries ~base_dir ~connector ~scope =
  Cross_context_mutex.with_lock directories_lock (fun () ->
    let file_path = names_path ~base_dir ~connector ~scope in
    match Hashtbl.find_opt sorted_directories file_path with
    | Some snapshot -> snapshot
    | None ->
      let snapshot =
        directory_for_path file_path
        |> Hashtbl.to_seq
        |> List.of_seq
        |> List.sort (fun (left, _) (right, _) -> String.compare left right)
      in
      Hashtbl.replace sorted_directories file_path snapshot;
      snapshot)
;;

let path ~base_dir ~connector ~scope =
  names_path ~base_dir ~connector ~scope
;;

let default_page_limit = 100
let max_page_limit = 500

type page =
  { total : int
  ; mappings : (string * string) list
  ; next_after_id : string option
  ; has_more : bool
  }

let page entries ~after_id ~limit =
  let entries =
    match after_id with
    | None -> entries
    | Some cursor ->
      List.filter (fun (id, _) -> String.compare id cursor > 0) entries
  in
  let total = List.length entries in
  let mappings = List.take limit entries in
  let next_after_id =
    match List.rev mappings with
    | (id, _) :: _ -> Some id
    | [] -> None
  in
  { total
  ; mappings
  ; next_after_id
  ; has_more = List.length mappings < total
  }
;;
