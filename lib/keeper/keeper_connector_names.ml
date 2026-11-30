(* Names for what a connector brings in -- people and places -- kept across
   restarts. Live connector answers always win; this store only recalls a name
   seen before when the current event has none. Person and channel id spaces
   remain separate through [scope]. *)

let sanitize_name name =
  Workspace_utils_backend_setup.sanitize_namespace_segment name
;;

type scope =
  | Person
  | Channel
  | Server
  | Role

let scope_segment = function
  | Person -> "people"
  | Channel -> "channels"
  | Server -> "servers"
  | Role -> "roles"
;;

let dirname = "connector_names"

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
