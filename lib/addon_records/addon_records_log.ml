module Disk = Addon_records_disk
module Json = Addon_records_json

module type EVENT = sig
  type t

  val name : t -> string
  val to_json : t -> Yojson.Safe.t
  val of_json : Yojson.Safe.t -> (t, Addon_records_errors.log_error) result
  val equal : t -> t -> bool
end

type error = [ Addon_records_errors.log_error | Addon_records_errors.io_error ]

let ( let* ) = Result.bind

module Make (Event : EVENT) = struct
  type identity = int * int

  let identity (stat : Unix.stats) = stat.st_dev, stat.st_ino

  type t = {
    directory : string;
    (* The folders that hold it, up to the worker's state folder. *)
    above : string list;
    path : string;
    (* Lines already decoded, the byte length of the complete lines, and
       the last of them. *)
    mutable events : Event.t list;
    mutable complete : int;
    mutable last_line : string;
    mutable source : identity option;
    (* Only a successful file and directory sync can establish this
       pair. A recovered reader never inherits another reader's proof. *)
    mutable synced : (identity * identity) option;
  }

  let create_in ~state folders =
    let directory, above =
      List.fold_left (fun (folder, above) name -> Filename.concat folder name, folder :: above) (state, []) folders in
    { directory; above; path = Filename.concat directory "log.jsonl"; events = []; complete = 0; last_line = "";
      source = None; synced = None }

  let create directory = create_in ~state:(Filename.dirname directory) [ Filename.basename directory ]

  let directory log = log.directory
  let path log = log.path

  (* The bytes one event is written as. *)
  let line event =
    Result.map (fun text -> text ^ "\n")
      (Json.dumps ~sort_keys:false ~separators:Json.Compact ~allow_nan:false (Event.to_json event))

  let unreadable event =
    match line event with
    | Error Json.Not_utf8 -> Some (Event.name event ^ " holds text UTF-8 cannot encode")
    | Error ((Json.Not_finite _ | Json.Repeated_key _) as problem) -> Some (Json.describe problem)
    | Ok text ->
      (match Json.of_string text with
       | Error problem -> Some problem
       | Ok value ->
         (match Event.of_json value with
          | Error (`Log_error problem) -> Some problem
          | Ok back -> if Event.equal back event then None else Some (Event.name event ^ " reads back differently")))

  let forget log =
    log.events <- []; log.complete <- 0; log.last_line <- "";
    log.source <- None; log.synced <- None

  let unread log descriptor =
    let stat = Unix.fstat descriptor in
    let file = identity stat in
    let width = String.length log.last_line + 1 in
    if log.source <> Some file || stat.st_size < log.complete
       || (log.complete > 0 &&
           not (String.equal (Disk.read_at descriptor (log.complete - width) width) (log.last_line ^ "\n")))
    then forget log;
    log.source <- Some file;
    let remaining = stat.st_size - log.complete in
    if remaining = 0 then "" else Disk.read_at descriptor log.complete remaining

  let decode log number text =
    let problem detail = Error (`Log_error (Printf.sprintf "line %d of %s %s" number log.path detail)) in
    match Json.of_string text with
    | Error detail -> problem ("is not JSON: " ^ detail)
    | Ok value ->
      (match Event.of_json value with
       | Ok event -> Ok event
       | Error (`Log_error detail) -> Error (`Log_error (Printf.sprintf "line %d of %s: %s" number log.path detail)))

  (* The events and the byte length of the complete lines. *)
  let scan log =
    let read = Disk.using log.path [ Unix.O_RDONLY ] 0
        ~missing:(fun () -> forget log; Ok None)
        (fun descriptor -> Ok (Some (unread log descriptor))) in
    match read with
    | Error problem -> Error problem
    | Ok None -> Ok ([], 0)
    | Ok (Some "") -> Ok (log.events, log.complete)
    | Ok (Some data) ->
      let complete = match String.rindex_opt data '\n' with Some at -> at + 1 | None -> 0 in
      let lines = if complete = 0 then [] else String.split_on_char '\n' (String.sub data 0 (complete - 1)) in
      let first = List.length log.events + 1 in
      let rec go number decoded = function
        | [] -> Ok (List.rev decoded)
        | text :: rest -> let* event = decode log number text in go (number + 1) (event :: decoded) rest in
      let* events = go first [] lines in
      (match List.rev lines with
       | last :: _ ->
         log.events <- log.events @ events;
         log.complete <- log.complete + complete;
         log.last_line <- last
       | [] -> ());
      Ok (log.events, log.complete)

  let read log = Result.map fst (scan log)

  (* A file must be synced after every write. Its directory entry needs
     syncing only until this worker has seen it succeed for this file
     in this directory. This includes a retry following an earlier EIO. *)
  let sync ~fsync log file descriptor =
    fsync descriptor;
    let entry = file, identity (Unix.stat log.directory) in
    if log.synced = Some entry then Ok ()
    else
      let* () = Disk.sync_folders ~fsync (log.directory :: log.above) in
      log.source <- Some file;
      log.synced <- Some entry;
      Ok ()

  let using_log log flags f =
    Disk.using log.path flags 0o600
      ~missing:(fun () -> Error (Disk.io "open" log.path Unix.ENOENT))
      (fun descriptor ->
        let file = identity (Unix.fstat descriptor) in
        match log.source with
        | Some seen when seen <> file ->
          Error (`Log_error "the log was replaced after it was read")
        | None | Some _ -> f file descriptor)

  let write_all ~fsync log complete payload =
    let flags = match log.source with
      | None -> [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL ]
      | Some _ -> [ Unix.O_WRONLY ] in
    using_log log flags (fun file descriptor ->
      Unix.ftruncate descriptor complete;  (* cut off an unfinished write *)
      ignore (Unix.lseek descriptor complete Unix.SEEK_SET : int);
      Disk.write_all descriptor payload;
      sync ~fsync log file descriptor)

  let confirm ?writes log =
    Addon_records_writes.perform writes (fun ~fsync ->
      using_log log [ Unix.O_RDONLY ] (sync ~fsync log))

  let append ?writes log events =
    match events with
    | [] -> Ok ()
    | _ :: _ ->
      (* A line that would not read back would make the whole log unreadable. *)
      let* () = match List.find_map unreadable events with
        | Some problem -> Error (`Log_error problem)
        | None -> Ok () in
      let* _, complete = scan log in
      let* lines = List.fold_right (fun event rest ->
          let* rest = rest in
          match line event with
          | Ok text -> Ok (text :: rest)
          | Error problem -> Error (`Log_error (Json.describe problem))) events (Ok []) in
      let payload = String.concat "" lines in
      Addon_records_writes.perform writes (fun ~fsync ->
        let* () = Disk.make_directory ~fsync log.directory in
        write_all ~fsync log complete payload)
end
