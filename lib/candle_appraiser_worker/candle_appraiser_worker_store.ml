module Disk = Addon_records.Disk
module Json = Addon_records.Json
module Request = Candle_appraiser_worker_request
module Laws = Kept_request_laws

type held = (Request.t, string, Yojson.Safe.t) Laws.held
type t = { folder : string; fsync : Unix.file_descr -> unit }

let ( let* ) = Result.bind
let create ?(fsync = Unix.fsync) state = { folder = Filename.concat state "requests"; fsync }
let said result = Result.map_error Addon_records.Errors.message result
let suffix = ".json"
let name_of id = Digestif.SHA256.(to_hex (digest_string id)) ^ suffix

let to_json id : held -> Yojson.Safe.t = function
  | Laws.Waiting request -> Request.record request.sent
  | Laws.Judged (mark, judgment) -> `Assoc [ "request_id", `String id; "input", `String mark; "result", judgment ]

let of_json : Yojson.Safe.t -> (string * held, string) result = function
  | `Assoc [ "request", sent ] ->
    let* request = Request.read sent in
    Ok (request.id, Laws.Waiting request)
  | `Assoc [ "input", `String mark; "request_id", `String id; "result", (`Assoc _ as judgment) ] ->
    Ok (id, Laws.Judged (mark, judgment))
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error "it is neither a waiting request nor a judged one"

let read store name =
  let path = Filename.concat store.folder name in
  let record =
    let* text = said (Disk.using path [ Unix.O_RDONLY ] 0
        ~missing:(fun () -> Error (Disk.io "open" path Unix.ENOENT))
        (fun descriptor -> Ok (Disk.read_at descriptor 0 max_int))) in
    let* json = Json.of_string text in
    let* id, held = of_json json in
    if String.equal (name_of id) name then Ok (id, held) else Error "it is the record of another request" in
  Result.map_error (fun problem -> Printf.sprintf "the record %s cannot be read: %s" name problem) record

let names folder = match Sys.readdir folder with
  | names -> Ok (List.filter (fun name -> Filename.check_suffix name suffix) (Array.to_list names))
  | exception Sys_error problem -> Error problem

let load store =
  let* () = said (Disk.make_directory ~fsync:store.fsync store.folder) in
  let* () = said (Disk.sync_entry ~fsync:store.fsync store.folder) in
  let* names = names store.folder in
  List.fold_left (fun kept name ->
      let* kept = kept in
      let* record = read store name in
      Ok (record :: kept)) (Ok []) names

let write store id held =
  let* text = Request.kept_text (to_json id held) in
  let path = Filename.concat store.folder (name_of id) in
  said (Disk.replace ~fsync:store.fsync ~temporary:(path ^ ".tmp") path text)
