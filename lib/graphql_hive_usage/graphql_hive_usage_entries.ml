module Coordinates = Graphql_hive_coordinates
module Report = Graphql_hive_usage_report

type problem =
  | Unparsable of string
  | Collect_failed of Coordinates.error
  | No_coordinates

let problem_to_string = function
  | Unparsable reason -> "the query does not parse again: " ^ reason
  | Collect_failed error -> "coordinates: " ^ Coordinates.error_to_string error
  | No_coordinates -> "the operation reached no coordinate"
;;

(* Query text, operation name, set variable names. *)
type key = string * string option * string list

type t =
  { lock : Mutex.t
  ; max_entries : int
  ; max_query_bytes : int
  ; parse : string -> (Graphql_parser.document, string) result
  ; schema : Coordinates.schema
  ; on_problem : problem -> unit
  ; entries : (key, (Report.entry, problem) result) Hashtbl.t
  ; order : key Queue.t  (** oldest first *)
  ; long_failures : (string, problem) Hashtbl.t
        (** problems of queries over [max_query_bytes], by the SHA-1 of
            their key, so a failing long query is computed once *)
  ; long_order : string Queue.t
  }

let create ~max_entries ~max_query_bytes ~parse ~on_problem schema =
  { lock = Mutex.create ()
  ; max_entries
  ; max_query_bytes
  ; parse
  ; schema
  ; on_problem
  ; entries = Hashtbl.create max_entries
  ; order = Queue.create ()
  ; long_failures = Hashtbl.create max_entries
  ; long_order = Queue.create ()
  }
;;

let compute t ~query ~operation_name variables =
  let result =
    let open Result.Syntax in
    let* document = Result.map_error (fun reason -> Unparsable reason) (t.parse query) in
    let* coordinates =
      Result.map_error
        (fun error -> Collect_failed error)
        (Coordinates.collect t.schema variables document)
    in
    Option.to_result ~none:No_coordinates
      (Report.entry ~request_operation_name:operation_name ~document ~coordinates)
  in
  Result.iter_error t.on_problem result;
  result
;;

let keep_in table order ~max_entries key value =
  if not (Hashtbl.mem table key)
  then (
    Hashtbl.replace table key value;
    Queue.push key order;
    if Queue.length order > max_entries then Hashtbl.remove table (Queue.pop order))
;;

let keep t key value =
  Mutex.protect t.lock (fun () -> keep_in t.entries t.order ~max_entries:t.max_entries key value)
;;

let long_key ~query ~operation_name set_names =
  Digestif.SHA1.(
    to_hex
      (digest_string
         (String.concat "\n" (query :: Option.value operation_name ~default:"" :: set_names))))
;;

(* A long query is counted every time it succeeds; a failure is kept so it
   is computed, and heard, once. *)
let long_entry t ~query ~operation_name variables =
  let digest = long_key ~query ~operation_name (Coordinates.set_names variables) in
  match Mutex.protect t.lock (fun () -> Hashtbl.find_opt t.long_failures digest) with
  | Some problem -> Error problem
  | None ->
    let value = compute t ~query ~operation_name variables in
    Result.iter_error
      (fun problem ->
        Mutex.protect t.lock (fun () ->
          keep_in t.long_failures t.long_order ~max_entries:t.max_entries digest problem))
      value;
    value
;;

let entry t ~query ~operation_name ~variables =
  if String.length query > t.max_query_bytes
  then long_entry t ~query ~operation_name variables
  else (
    let key = query, operation_name, Coordinates.set_names variables in
    match Mutex.protect t.lock (fun () -> Hashtbl.find_opt t.entries key) with
    | Some value -> value
    | None ->
      (* Counted outside the lock: two first requests may both count, and
         the first to finish is kept. *)
      let value = compute t ~query ~operation_name variables in
      keep t key value;
      value)
;;

let cached t = Mutex.protect t.lock (fun () -> Hashtbl.length t.entries)
