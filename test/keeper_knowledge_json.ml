(** JSON and file helpers of the Keeper knowledge evaluation. Every file
    the tool reads is JSONL whose first row is a header naming the file's
    schema. *)

let ( let* ) = Result.bind

let field name = function
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | Some value -> Ok value
     | None -> Error ("missing field " ^ name))
  | (_ : Yojson.Safe.t) -> Error ("not an object where " ^ name ^ " is read")
;;

let string_field name json =
  let* value = field name json in
  match value with
  | `String text -> Ok text
  | (_ : Yojson.Safe.t) -> Error (name ^ " is not a string")
;;

let is_blank text = String.equal (String.trim text) ""

(* A string that must say something. *)
let text_field name json =
  let* text = string_field name json in
  if is_blank text then Error (name ^ " is blank") else Ok text
;;

(* Refuses a field the reader would drop without a word. *)
let only_fields names = function
  | `Assoc fields ->
    (match List.find_opt (fun (name, (_ : Yojson.Safe.t)) -> not (List.exists (String.equal name) names)) fields with
     | Some (name, (_ : Yojson.Safe.t)) -> Error ("unknown field " ^ name)
     | None -> Ok ())
  | (_ : Yojson.Safe.t) -> Error "not an object"
;;

let int_field name json =
  let* value = field name json in
  match value with
  | `Int number -> Ok number
  | (_ : Yojson.Safe.t) -> Error (name ^ " is not an integer")
;;

let float_field name json =
  let* value = field name json in
  match value with
  | `Float number -> Ok number
  | `Int number -> Ok (Float.of_int number)
  | (_ : Yojson.Safe.t) -> Error (name ^ " is not a number")
;;

let bool_field name json =
  let* value = field name json in
  match value with
  | `Bool flag -> Ok flag
  | (_ : Yojson.Safe.t) -> Error (name ^ " is not a boolean")
;;

let list_field name json =
  let* value = field name json in
  match value with
  | `List items -> Ok items
  | (_ : Yojson.Safe.t) -> Error (name ^ " is not a list")
;;

(* The items, or the first error in list order. *)
let all results =
  let rec go items = function
    | [] -> Ok (List.rev items)
    | Ok item :: rest -> go (item :: items) rest
    | Error detail :: (_ : (_, string) result list) -> Error detail
  in
  go [] results
;;

let read_file path =
  match In_channel.with_open_bin path In_channel.input_all with
  | text -> Ok text
  | exception Sys_error detail -> Error detail
;;

let sha256_hex text = Digestif.SHA256.(to_hex (digest_string text))

(* The first index at or after [start] where [sub] begins in [text]. *)
let find_from ~sub text start =
  let length = String.length sub in
  let rec from index =
    if index + length > String.length text
    then None
    else if String.equal (String.sub text index length) sub
    then Some index
    else from (index + 1)
  in
  from start
;;

let contains ~sub text = String.length sub > 0 && Option.is_some (find_from ~sub text 0)

(* The file's SHA-256, its header and its other rows. The header must name
   [schema], so a file made for another step is refused and a file without
   a header does not lose its first row. *)
let read_rows ~schema path =
  let* text = read_file path in
  let numbered = List.mapi (fun index line -> index + 1, line) (String.split_on_char '\n' text) in
  let* rows =
    all
      (List.map
         (fun (number, line) ->
            match Yojson.Safe.from_string line with
            | json -> Ok json
            (* Yojson's own message holds a piece of the line. *)
            | exception Yojson.Json_error (_ : string) -> Error (Printf.sprintf "%s:%d is not JSON" path number))
         (List.filter (fun ((_ : int), line) -> not (String.equal line "")) numbered))
  in
  match rows with
  | [] -> Error (path ^ " is empty")
  | header :: rows ->
    (match string_field "schema" header with
     | Ok named when String.equal named schema -> Ok (sha256_hex text, header, rows)
     | Ok named -> Error (Printf.sprintf "%s is a %s file, not %s" path named schema)
     | Error (_ : string) -> Error (Printf.sprintf "%s has no header naming %s" path schema))
;;

(* Fails with [detail] and takes back the file it was found in. *)
let discard path detail =
  match Sys.remove path with
  | () -> Error detail
  | exception Sys_error removal -> Error (detail ^ "; the file stays: " ^ removal)
;;

(* Creates [path] 0600 and writes it through [f]. An existing file or link
   at [path] is refused, so the mode holds and no link is followed. When [f]
   or the close fails, the file is removed: no cut file stays to be read as
   complete. *)
let write_private path f =
  match open_out_gen [ Open_wronly; Open_creat; Open_excl; Open_binary ] 0o600 path with
  | exception Sys_error detail -> Error detail
  | channel ->
    (match f channel with
     | Ok value ->
       (match close_out channel with
        | () -> Ok value
        | exception Sys_error detail -> discard path detail)
     | Error detail ->
       close_out_noerr channel;
       discard path detail
     | exception Sys_error detail ->
       close_out_noerr channel;
       discard path detail
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       close_out_noerr channel;
       (match Sys.remove path with
        | () -> ()
        | exception Sys_error removal -> prerr_endline ("the partial file stays: " ^ removal));
       Printexc.raise_with_backtrace exn backtrace)
;;

(* {!write_private}, then [read], which reads the file the way the judge
   will. A file it refuses is removed. *)
let write_checked path ~read f =
  let* value = write_private path f in
  match read path with
  | Ok (_ : _) -> Ok value
  | Error detail -> discard path detail
;;

let write_row channel json =
  output_string channel (Yojson.Safe.to_string json);
  output_char channel '\n'
;;

let unique_ids ids =
  let sorted = List.sort String.compare ids in
  let rec first_repeat = function
    | a :: (b :: _ as rest) -> if String.equal a b then Some a else first_repeat rest
    | [ _ ] | [] -> None
  in
  match first_repeat sorted with
  | Some id -> Error (id ^ " appears twice")
  | None -> Ok ()
;;
