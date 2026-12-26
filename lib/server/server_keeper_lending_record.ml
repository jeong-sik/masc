module Lending = Keeper_process_lending_wire

type t = string

let of_keeper ~base_path ~keeper_name = Server_keeper_process_paths.loans ~base_path ~keeper_name

(* The process names its loans, and a name from outside is no file name. *)
let path t lease = Filename.concat t (Digest.to_hex (Digest.string lease) ^ ".json")

let because call argument cause =
  Printf.sprintf "%s %s: %s" call argument (Unix.error_message cause)
;;

let unlink path =
  match Unix.unlink path with
  | () | (exception Unix.Unix_error (Unix.ENOENT, _, _)) -> ()
  | exception Unix.Unix_error (cause, call, argument) ->
    Log.Server.error "keeper process: the record of a loan: %s" (because call argument cause)
;;

(* These are a few system calls on a small file and do not suspend, so a loan
   and its record change in one step for every other fiber of the domain. *)
let add t ({ lease; resource = _ } as held : Lending.held) =
  let path = path t lease in
  let text = Yojson.Safe.to_string (Lending.held_to_yojson held) in
  match
    let file = Unix.openfile path [ O_WRONLY; O_CREAT; O_TRUNC; O_CLOEXEC ] 0o600 in
    Fun.protect
      (fun () -> Unix.write_substring file text 0 (String.length text))
      ~finally:(fun () -> Unix.close file)
  with
  | (_ : int) -> Ok ()
  | exception Unix.Unix_error (cause, call, argument) ->
    unlink path;
    Error (because call argument cause)
;;

let remove t lease = unlink (path t lease)

let files t =
  match Sys.readdir t with
  | names -> List.map (Filename.concat t) (Array.to_list names)
  | exception Sys_error _ when not (Sys.file_exists t) -> []
;;

let all t =
  List.filter_map
    (fun path ->
       match
         In_channel.with_open_bin path In_channel.input_all
         |> Yojson.Safe.from_string |> Lending.held_of_yojson
       with
       | Ok held -> Some held
       (* An empty one is of a server that died before it said the loan. *)
       | Error detail | exception (Sys_error detail | Yojson.Json_error detail) ->
         Log.Server.error "keeper process: the record %s of a loan is not readable: %s" path detail;
         None)
    (files t)
;;

let clear t = List.iter unlink (files t)
