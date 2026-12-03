open Masc_desktop_chat

type t = { folder : Eio.Fs.dir_ty Eio.Path.t }

let make folder destination =
  (* Old unscoped files remain at the root. There is no way to tell which
     server or credential submitted them, so this store leaves them there. *)
  { folder = Eio.Path.(folder / Settings.destination_key destination) }

let extension = ".json"
let record_perm = 0o600

(* BLAKE2b-256 written as hex. *)
let hash_hex_length = 64

let file_name ~request_id = Digest.BLAKE256.to_hex (Digest.BLAKE256.string request_id) ^ extension

let is_lower_hex byte = (byte >= '0' && byte <= '9') || (byte >= 'a' && byte <= 'f')

let is_record_file_name name =
  String.ends_with ~suffix:extension name
  &&
  let stem = String.sub name 0 (String.length name - String.length extension) in
  String.length stem = hash_hex_length && String.for_all is_lower_hex stem

let save t (record : Chat_operation.record) =
  File_write.replace ~perm:record_perm t.folder
    (file_name ~request_id:record.request_id)
    (Stored_record_j.string_of_stored_record
       { keeper = record.keeper; request_id = record.request_id; body = record.body; accepted = record.accepted })

let remove t ~request_id =
  match Eio.Path.unlink Eio.Path.(t.folder / file_name ~request_id) with
  | () -> Ok ()
  | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> Ok ()
  | exception (Eio.Io _ as error) -> Error (Printexc.to_string error)

type problem =
  | Not_a_record of string
  | Under_another_name of string
  | Not_read of string

type unreadable = {
  name : string;
  problem : problem;
}

type loaded = {
  records : Chat_operation.record list;
  unreadable : unreadable list;
}

(* Exactly one JSON value of the record's shape, under the name its request
   id makes. *)
let read_record ~name contents : (Chat_operation.record, problem) result =
  match Yojson.Safe.from_string contents with
  | exception Yojson.Json_error message -> Error (Not_a_record message)
  | (_ : Yojson.Safe.t) -> (
    match Stored_record_j.stored_record_of_string contents with
    | exception Atdgen_runtime.Oj_run.Error message -> Error (Not_a_record message)
    | exception Yojson.Json_error message -> Error (Not_a_record message)
    | stored ->
      if file_name ~request_id:stored.request_id = name then
        Ok { keeper = stored.keeper; request_id = stored.request_id; body = stored.body; accepted = stored.accepted }
      else Error (Under_another_name stored.request_id))

let load t =
  match Eio.Path.read_dir t.folder with
  | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> Ok { records = []; unreadable = [] }
  | exception (Eio.Io _ as error) -> Error (Printexc.to_string error)
  | names ->
    let load_one loaded name =
      let left problem = { loaded with unreadable = loaded.unreadable @ [ { name; problem } ] } in
      match Eio.Path.load Eio.Path.(t.folder / name) with
      | exception (Eio.Io _ as error) -> left (Not_read (Printexc.to_string error))
      | contents -> (
        match read_record ~name contents with
        | Ok record -> { loaded with records = loaded.records @ [ record ] }
        | Error problem -> left problem)
    in
    Ok (List.fold_left load_one { records = []; unreadable = [] } (List.filter is_record_file_name names))
