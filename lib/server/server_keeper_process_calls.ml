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
  }

type asked =
  | Run_it
  | Under_way
  | Known of Wire.call_answer

(* The names come from the process, so they are not used as paths. *)
let file_name name = Digest.to_hex (Digest.string name)
let run_directory t run = Filename.concat t.directory (file_name run)

let path t ({ run; call } : Wire.call_id) =
  Filename.concat (run_directory t run) (file_name call ^ ".json")
;;

let open_ ~base_path ~keeper_name =
  { directory = Server_keeper_process_paths.calls ~base_path ~keeper_name
  ; here = Hashtbl.create 8
  }
;;

let remove path =
  match Unix.unlink path with
  | () | (exception Unix.Unix_error (Unix.ENOENT, _, _)) -> ()
;;

(* The run's directory is on the disk before the record is. It can be there
   without that: another call of the run may have made it just now. *)
let save t id record =
  match
    Eio_unix.run_in_systhread ~label:"keeper-process-call-directory" (fun () ->
      (match Unix.mkdir (run_directory t id.Wire.run) 0o700 with
       | () | (exception Unix.Unix_error (Unix.EEXIST, _, _)) -> ());
      Fs_compat.fsync_parent_directory t.directory)
  with
  | () ->
    Fs_compat.save_file_atomic (path t id) (Yojson.Safe.to_string (record_to_json record))
  | exception (Unix.Unix_error _ as exn) -> Error (Printexc.to_string exn)
;;

let not_recorded ({ run; call } : Wire.call_id) detail =
  Log.Server.error "keeper process: call %s of run %s is not recorded: %s" call run detail
;;

let load t id =
  match Fs_compat.load_file_opt (path t id) with
  | None -> Ok None
  | Some text ->
    (match record_of_json (Yojson.Safe.from_string text) with
     | Ok record -> Ok (Some record)
     | Error detail -> Error detail
     | exception Yojson.Json_error detail -> Error detail)
  | exception ((Sys_error _ | Unix.Unix_error _) as exn) -> Error (Printexc.to_string exn)
;;

let conclude t id answer =
  Hashtbl.replace t.here id (Has_answer answer);
  Result.iter_error (not_recorded id) (save t id (Ended answer));
  if not (Hashtbl.mem t.here id) then remove (path t id)
;;

let answer t id answer =
  match Hashtbl.find_opt t.here id with
  | Some Runs_now -> conclude t id answer
  | Some (Has_answer _) | None -> ()
;;

let ask t id =
  match Hashtbl.find_opt t.here id with
  | Some Runs_now -> Under_way
  | Some (Has_answer answer) -> Known answer
  | None ->
    (match load t id with
     | Ok None ->
       Hashtbl.replace t.here id Runs_now;
       (match save t id Started with
        | Ok () -> Run_it
        | Error detail ->
          not_recorded id detail;
          let refused =
            Wire.Call_refused ("The server could not record the call, so it did not run: " ^ detail)
          in
          Hashtbl.replace t.here id (Has_answer refused);
          Known refused)
     | Ok (Some (Ended answer)) -> Known answer
     | Ok (Some Started) ->
       conclude t id Outcome_unknown;
       Known Outcome_unknown
     | Error detail ->
       Log.Server.error "keeper process: the record of call %s of run %s is not readable: %s"
         id.call id.run detail;
       conclude t id Outcome_unknown;
       Known Outcome_unknown)
;;

let settled t (id : Wire.call_id) =
  Hashtbl.remove t.here id;
  remove (path t id);
  let run_goes_on = Hashtbl.fold (fun (other : Wire.call_id) _ found -> found || String.equal other.run id.run) t.here false in
  if not run_goes_on
  then (
    match Unix.rmdir (run_directory t id.run) with
    | () | (exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTEMPTY | Unix.EEXIST), _, _)) -> ())
;;

let resumable_runs ~base_path ~keeper_name =
  let path =
    Keeper_chat_operation_store.path_for_keeper ~keeper_name
      ~keepers_runtime_dir:(Common.keepers_runtime_dir_of_base ~base_path)
  in
  if not (Sys.file_exists path)
  then Ok []
  else
    Keeper_chat_operation_store.read_file ~path Keeper_chat_operation_settlement.active_native_calls
    |> Result.map
         (List.map (fun (call : Keeper_native_call.t) ->
            Agent_core.Agent.execution_locator_run_id call.locator))
;;

let keep_only t ~runs =
  Hashtbl.filter_map_inplace
    (fun (id : Wire.call_id) known -> if List.mem id.run runs then Some known else None)
    t.here;
  let kept = List.map file_name runs in
  Array.iter
    (fun name ->
       if not (List.mem name kept) then Fs_compat.remove_tree (Filename.concat t.directory name))
    (Sys.readdir t.directory)
;;
