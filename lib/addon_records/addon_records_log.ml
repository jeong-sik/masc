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
  type t = {
    directory : string;
    path : string;
    (* Lines already decoded, the byte length of the complete lines, and
       the last of them. *)
    mutable events : Event.t list;
    mutable complete : int;
    mutable last_line : string;
  }

  let create directory =
    { directory; path = Filename.concat directory "log.jsonl"; events = []; complete = 0; last_line = "" }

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
      (match Yojson.Safe.from_string text with
       | exception Yojson.Json_error problem -> Some problem
       | value ->
         (match Event.of_json value with
          | Error (`Log_error problem) -> Some problem
          | Ok back -> if Event.equal back event then None else Some (Event.name event ^ " reads back differently")))

  let forget log = log.events <- []; log.complete <- 0; log.last_line <- ""

  (* Where the bytes not yet decoded start, and those bytes. *)
  let unread log descriptor =
    let start =
      if log.complete = 0 then 0
      else begin
        let size = (Unix.fstat descriptor).Unix.st_size in
        let width = String.length log.last_line + 1 in
        if size < log.complete
           || not (String.equal (Disk.read_at descriptor (log.complete - width) width) (log.last_line ^ "\n"))
        then (forget log; 0)
        else log.complete
      end in
    (start, Disk.read_from descriptor start)

  let decode log number text =
    let problem detail = Error (`Log_error (Printf.sprintf "line %d of %s %s" number log.path detail)) in
    if not (String.is_valid_utf_8 text) then problem "is not JSON: it is not UTF-8"
    else
      match Yojson.Safe.from_string text with
      | exception Yojson.Json_error detail -> problem ("is not JSON: " ^ detail)
      | value ->
        (match Event.of_json value with
         | Ok event -> Ok event
         | Error (`Log_error detail) -> Error (`Log_error (Printf.sprintf "line %d of %s: %s" number log.path detail)))

  (* The events and the byte length of the complete lines. *)
  let scan log =
    match Unix.openfile log.path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> forget log; Ok ([], 0)
    | exception Unix.Unix_error (error, _, _) -> Error (Disk.io "open" log.path error)
    | descriptor ->
      let read = match unread log descriptor with
        | read -> Ok read
        | exception Unix.Unix_error (error, _, _) -> Error (Disk.io "read" log.path error) in
      Disk.close descriptor;
      let* start, data = read in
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
         log.complete <- start + complete;
         log.last_line <- last
       | [] -> ());
      Ok (log.events, log.complete)

  let read log = Result.map fst (scan log)

  let write_all log complete payload =
    match Unix.openfile log.path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_CLOEXEC ] 0o600 with
    | exception Unix.Unix_error (error, _, _) -> Error (Disk.io "open" log.path error)
    | descriptor ->
      let written = match
          Unix.ftruncate descriptor complete;  (* cut off an unfinished write *)
          ignore (Unix.lseek descriptor complete Unix.SEEK_SET : int);
          ignore (Unix.write_substring descriptor payload 0 (String.length payload) : int);
          Unix.fsync descriptor
        with
        | () -> Ok ()
        | exception Unix.Unix_error (error, _, _) -> Error (Disk.io "write" log.path error) in
      Disk.close descriptor;
      written

  let append log events =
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
      let created = not (Sys.file_exists log.path) in
      let* () = Disk.make_directory log.directory in
      let* () = write_all log complete (String.concat "" lines) in
      if created then Disk.fsync_directory log.directory else Ok ()
end
