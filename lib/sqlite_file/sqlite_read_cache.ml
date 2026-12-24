module File = Sqlite_database_file

type ('key, 'value) reader =
  { path : string
  ; file : File.t
  ; db : Sqlite3.db
  ; version : int option
  ; answers : ('key * 'value) list
  }

type ('key, 'value) t =
  { storage : Sqlite_file.t
  ; capacity : int
  ; max_idle_per_path : int
  ; configure : Sqlite3.db -> unit
  ; lock : Mutex.t
  ; mutable epoch : unit ref
  ; mutable idle : ('key, 'value) reader list
  }

let create ~storage ~capacity ~max_idle_per_path ~configure =
  if capacity <= 0 || max_idle_per_path <= 0 then invalid_arg "Sqlite_read_cache.create";
  { storage; capacity; max_idle_per_path; configure
  ; lock = Mutex.create (); epoch = ref (); idle = [] }
;;

let close db =
  ignore (Sqlite3.db_close db : bool);
  ignore (Sys.opaque_identity db)
;;

let dispose readers = List.iter (fun reader -> close reader.db) readers

let clear pool =
  let readers =
    Mutex.protect pool.lock (fun () ->
      let readers = pool.idle in
      pool.idle <- [];
      pool.epoch <- ref ();
      readers)
  in
  dispose readers
;;

let data_version db =
  let value = ref None in
  let cb = function
    | [| v |] -> value := int_of_string_opt v
    | _ -> ()
  in
  let rc = Sqlite3.exec_not_null_no_headers db ~cb "PRAGMA data_version" in
  if not (Sqlite3.Rc.is_success rc)
  then Error ("SQLite data version: " ^ Sqlite3.Rc.to_string rc)
  else
    match !value with
    | Some version -> Ok version
    | None -> Error "SQLite returned no data version"
;;

(* Only idle readers are shared. Checking out removes both the handle and
   its answers. The next caller can open an independent, concurrent reader. *)
let checkout pool ~path ~file =
  let rec take prev retired = function
    | [] -> None, List.rev prev, retired
    | h :: rest when not (String.equal h.path path) -> take (h :: prev) retired rest
    | h :: rest when File.same h.file file -> Some h, List.rev_append prev rest, retired
    | h :: rest -> take prev (h :: retired) rest
  in
  let reader, epoch, retired =
    Mutex.protect pool.lock (fun () ->
      let reader, idle, retired = take [] [] pool.idle in
      pool.idle <- idle;
      reader, pool.epoch, retired)
  in
  dispose retired;
  reader, epoch
;;

(* Retain the most recently used readers and their results within one
   budget. A miss never clears unrelated workspaces. *)
let release pool epoch reader =
  let rec retain places slots keep retired = function
    | [] -> List.rev keep, retired
    | rest when places <= 0 -> List.rev keep, List.rev_append retired rest
    | h :: rest ->
      let same = String.equal reader.path h.path in
      if same && (slots <= 0 || not (File.same reader.file h.file))
      then retain places slots keep (h :: retired) rest
      else
        let cost = max 1 (List.length h.answers) in
        let h = if cost <= places then h else { h with answers = List.take places h.answers } in
        retain (places - cost) (if same then slots - 1 else slots) (h :: keep) retired rest
  in
  let retired =
    Mutex.protect pool.lock (fun () ->
      if epoch != pool.epoch then [ reader ]
      else
        let idle, retired =
          retain pool.capacity pool.max_idle_per_path [] [] (reader :: pool.idle)
        in
        pool.idle <- idle;
        retired)
  in
  dispose retired
;;

let open_reader pool ~path ~file =
  match File.path_for_open ~path (Some file) with
  | Error _ as error -> error
  | Ok opened_as ->
    match Sqlite_file.open_reader pool.storage opened_as with
    | Error _ as error -> error
    | Ok db ->
      let prepare () =
        match File.verify ~path ~opened_as ~expected:(Some file) with
        | Error _ as error -> error
        | Ok file ->
          pool.configure db;
          Ok { path; file; db; version = None; answers = [] }
      in
      (match prepare () with
       | Ok _ as ok -> ok
       | Error _ as error -> close db; error
       | exception exn -> close db; raise exn)
;;

let read pool ~path ~follow ~present ~key ~valid ~cacheable ~error ~load =
  let query reader =
    let version = Result.to_option (data_version reader.db) in
    let answers =
      match version, reader.version with
      | Some a, Some b when Int.equal a b -> reader.answers
      | Some _, _ | None, _ -> []
    in
    let remember value =
      { reader with version; answers = (key, value) :: List.remove_assoc key answers }
    in
    match List.assoc_opt key answers with
    | Some value when valid value -> Ok (value, remember value)
    | Some _ | None ->
      match load ~file:reader.file reader.db with
      | Error _ as failure -> failure
      | Ok value ->
        let stable =
          match version with
          | None -> false
          | Some before ->
            cacheable value && data_version reader.db = Ok before
        in
        let updated =
          if stable then remember value else { reader with version = None; answers = [] }
        in
        Ok (value, updated)
  in
  let use file =
    let existing, epoch = checkout pool ~path ~file in
    match (match existing with Some h -> Ok h | None -> open_reader pool ~path ~file) with
    | Error detail -> Error (error detail)
    | Ok reader ->
      (match query reader with
       | Ok (value, updated) when File.current ~path file ->
         release pool epoch updated;
         Ok (Some value)
       | Ok _ ->
         close reader.db;
         Error (error "SQLite database selection changed during read")
       | Error _ as failure -> close reader.db; failure
       | exception exn -> close reader.db; raise exn)
  in
  try
    match File.inspect ~follow path with
    | Error detail -> Error (error detail)
    | Ok (Some file) when present file -> use file
    | Ok (Some _ | None) -> Ok None
  with Sqlite3.Error detail | Sqlite3.SqliteError detail ->
    Error (error ("SQLite read: " ^ detail))
;;
