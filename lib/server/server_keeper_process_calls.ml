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

type t =
  { directory : string
  ; under_way : (Wire.call_id, unit) Hashtbl.t
  }

type asked =
  | Run_it
  | Under_way
  | Known of Wire.call_answer
  | Not_a_call_id of string

exception Record_failed of string

let open_ ~base_path ~keeper_name =
  { directory = Server_keeper_process_paths.calls ~base_path ~keeper_name
  ; under_way = Hashtbl.create 8
  }
;;

let path t call_id = Filename.concat t.directory (call_id ^ ".json")

let save t call_id record =
  match
    Fs_compat.save_file_atomic (path t call_id) (Yojson.Safe.to_string (record_to_json record))
  with
  | Ok () -> ()
  | Error detail -> raise (Record_failed detail)
;;

let load t call_id =
  Fs_compat.load_file_opt (path t call_id)
  |> Option.map (fun text ->
    match record_of_json (Yojson.Safe.from_string text) with
    | Ok record -> record
    | Error detail -> raise (Record_failed ("the record of a call does not decode: " ^ detail))
    | exception Yojson.Json_error detail ->
      raise (Record_failed ("the record of a call does not decode: " ^ detail)))
;;

(* The id names a file, so only an id of the shape {!Random_id.uuid_v7} makes
   goes further. *)
let ask t call_id =
  match Random_id.parse_uuid_v7 call_id with
  | Error detail -> Not_a_call_id detail
  | Ok (_ : string) ->
    if Hashtbl.mem t.under_way call_id
    then Under_way
    else (
      Hashtbl.replace t.under_way call_id ();
      match load t call_id with
      | None ->
        save t call_id Started;
        Run_it
      | Some (Ended answer) ->
        Hashtbl.remove t.under_way call_id;
        Known answer
      | Some Started ->
        Hashtbl.remove t.under_way call_id;
        save t call_id (Ended Outcome_unknown);
        Known Outcome_unknown
      | exception exn ->
        let backtrace = Printexc.get_raw_backtrace () in
        Hashtbl.remove t.under_way call_id;
        Printexc.raise_with_backtrace exn backtrace)
;;

let answer t call_id answer =
  save t call_id (Ended answer);
  Hashtbl.remove t.under_way call_id
;;

let remove path =
  match Unix.unlink path with
  | () | (exception Unix.Unix_error (Unix.ENOENT, _, _)) -> ()
;;

let kept t call_id =
  match Random_id.parse_uuid_v7 call_id with
  | Ok (_ : string) -> remove (path t call_id)
  | Error detail -> Log.Keeper.warn "keeper process: a kept answer names no call: %s" detail
;;

let forget_all t =
  Hashtbl.reset t.under_way;
  Array.iter (fun name -> remove (Filename.concat t.directory name)) (Sys.readdir t.directory)
;;
