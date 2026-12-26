module Wire = Keeper_process_wire

type record =
  | Started
  | Ended of Wire.call_answer

let record_to_json = function
  | Started -> `Null
  | Ended answer -> Wire.call_answer_to_yojson answer
;;

let record_of_json = function
  | `Null -> Ok Started
  | json -> Result.map (fun answer -> Ended answer) (Wire.call_answer_of_yojson json)
;;

type known =
  | Runs_now
  | Has_answer of Wire.call_answer

(* One domain runs the host. A write suspends, so what it changes is looked at
   again after it. *)
type t =
  { directory : string
  ; here : (Wire.call_id, known) Hashtbl.t  (** What this server did or does. *)
  ; mutable settled_below : Wire.call_id
  ; mutable process_ended : bool
  }

type asked =
  | Run_it
  | Under_way
  | Known of Wire.call_answer
  | Settled

let mark t = Filename.concat t.directory "settled.json"
let path t call_id = Filename.concat t.directory (Printf.sprintf "%d.json" call_id)

let empty directory =
  { directory; here = Hashtbl.create 8; settled_below = 0; process_ended = false }
;;

(* Each process has a directory of its own, so a call of the one before it that
   is still being recorded never touches its numbers. The names sort by when
   they were made. *)
let new_directory calls =
  let directory = Filename.concat calls (Random_id.uuid_v7 ()) in
  Fs_compat.mkdir_p directory;
  directory
;;

let open_ ~base_path ~keeper_name =
  let calls = Server_keeper_process_paths.calls ~base_path ~keeper_name in
  let directories = Sys.readdir calls in
  Array.sort (fun one other -> String.compare other one) directories;
  let t =
    empty
      (match directories with
       | [||] -> new_directory calls
       | _ -> Filename.concat calls directories.(0))
  in
  (match Fs_compat.load_file_opt (mark t) with
   | None -> ()
   | Some text -> t.settled_below <- Yojson.Safe.(Util.to_int (from_string text)));
  t
;;

let remove path =
  match Unix.unlink path with
  | () | (exception Unix.Unix_error (Unix.ENOENT, _, _)) -> ()
;;

let start_over t =
  t.process_ended <- true;
  let calls = Filename.dirname t.directory in
  let earlier = Sys.readdir calls in
  let next = empty (new_directory calls) in
  Array.iter (fun name -> Fs_compat.remove_tree (Filename.concat calls name)) earlier;
  next
;;

let of_running_process t = not t.process_ended

let save t call_id record =
  Fs_compat.save_file_atomic (path t call_id) (Yojson.Safe.to_string (record_to_json record))
;;

let not_recorded call_id detail =
  Log.Server.error "keeper process: call %d is not recorded: %s" call_id detail
;;

let load t call_id =
  match Fs_compat.load_file_opt (path t call_id) with
  | None -> Ok None
  | Some text ->
    (match record_of_json (Yojson.Safe.from_string text) with
     | Ok record -> Ok (Some record)
     | Error detail -> Error detail
     | exception Yojson.Json_error detail -> Error detail)
  | exception ((Sys_error _ | Unix.Unix_error _) as exn) -> Error (Printexc.to_string exn)
;;

let answer t call_id answer =
  if not (t.process_ended || call_id < t.settled_below)
  then (
    Hashtbl.replace t.here call_id (Has_answer answer);
    Result.iter_error (not_recorded call_id) (save t call_id (Ended answer));
    if call_id < t.settled_below then remove (path t call_id))
;;

let ask t call_id =
  if call_id < t.settled_below
  then Settled
  else (
    match Hashtbl.find_opt t.here call_id with
    | Some Runs_now -> Under_way
    | Some (Has_answer answer) -> Known answer
    | None ->
      (match load t call_id with
       | Ok None ->
         Hashtbl.replace t.here call_id Runs_now;
         (match save t call_id Started with
          | Ok () -> Run_it
          | Error detail ->
            not_recorded call_id detail;
            let refused =
              Wire.Call_refused ("The server could not record the call, so it did not run: " ^ detail)
            in
            Hashtbl.replace t.here call_id (Has_answer refused);
            Known refused)
       | Ok (Some (Ended answer)) -> Known answer
       | Ok (Some Started) ->
         answer t call_id Outcome_unknown;
         Known Outcome_unknown
       | Error detail ->
         Log.Server.error "keeper process: the record of call %d is not readable: %s" call_id
           detail;
         answer t call_id Outcome_unknown;
         Known Outcome_unknown))
;;

let settled t ~below =
  let first = t.settled_below in
  if below > first
  then (
    match Fs_compat.save_file_atomic (mark t) (string_of_int below) with
    | Error detail ->
      (* The records stay, and the next mark takes them along. *)
      Log.Server.error "keeper process: the mark of settled calls is not written: %s" detail
    | Ok () ->
      t.settled_below <- below;
      for call_id = first to below - 1 do
        Hashtbl.remove t.here call_id;
        remove (path t call_id)
      done)
;;
