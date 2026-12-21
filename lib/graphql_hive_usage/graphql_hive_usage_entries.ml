module Coordinates = Graphql_hive_coordinates
module Report = Graphql_hive_usage_report

type problem =
  | Collect_failed of Coordinates.error
  | No_coordinates

let problem_to_string = function
  | Collect_failed error -> "coordinates: " ^ Coordinates.error_to_string error
  | No_coordinates -> "the operation reached no coordinate"
;;

(* Query text, operation name, set variable names. *)
type key = string * string option * string list

type t =
  { lock : Mutex.t
  ; max_entries : int
  ; max_query_bytes : int
  ; schema : Coordinates.schema
  ; on_problem : problem -> unit
  ; entries : (key, (Report.entry, problem) result) Hashtbl.t
  ; order : key Queue.t  (** oldest first *)
  }

let create ~max_entries ~max_query_bytes ~on_problem schema =
  { lock = Mutex.create ()
  ; max_entries
  ; max_query_bytes
  ; schema
  ; on_problem
  ; entries = Hashtbl.create max_entries
  ; order = Queue.create ()
  }
;;

let compute t ~operation_name variables document =
  let result =
    match Coordinates.collect t.schema variables document with
    | Error error -> Error (Collect_failed error)
    | Ok coordinates ->
      Option.to_result ~none:No_coordinates
        (Report.entry ~request_operation_name:operation_name ~document ~coordinates)
  in
  Result.iter_error t.on_problem result;
  result
;;

let keep t key value =
  Mutex.protect t.lock (fun () ->
    if not (Hashtbl.mem t.entries key)
    then (
      Hashtbl.replace t.entries key value;
      Queue.push key t.order;
      if Queue.length t.order > t.max_entries
      then Hashtbl.remove t.entries (Queue.pop t.order)))
;;

let entry t ~query ~operation_name ~variables document =
  if String.length query > t.max_query_bytes
  then compute t ~operation_name variables document
  else (
    let key = query, operation_name, Coordinates.set_names variables in
    match Mutex.protect t.lock (fun () -> Hashtbl.find_opt t.entries key) with
    | Some value -> value
    | None ->
      (* Counted outside the lock: two first requests may both count, and
         the first to finish is kept. *)
      let value = compute t ~operation_name variables document in
      keep t key value;
      value)
;;

let cached t = Mutex.protect t.lock (fun () -> Hashtbl.length t.entries)
