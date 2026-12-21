(** JSON and file helpers of the Keeper knowledge evaluation. Every file
    the tool reads is JSONL with a header row first. *)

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

let all results =
  List.fold_right
    (fun result acc ->
       let* items = acc in
       let* item = result in
       Ok (item :: items))
    results (Ok [])
;;

let read_file path =
  match In_channel.with_open_bin path In_channel.input_all with
  | text -> Ok text
  | exception Sys_error detail -> Error detail
;;

let sha256_hex text = Digestif.SHA256.(to_hex (digest_string text))

(* Rows of a JSONL file, the first one apart: every file this tool reads
   starts with a header row. *)
let read_rows path =
  let* text = read_file path in
  let lines = String.split_on_char '\n' text |> List.filter (fun line -> not (String.equal line "")) in
  let* rows =
    all
      (List.mapi
         (fun number line ->
            match Yojson.Safe.from_string line with
            | json -> Ok json
            | exception Yojson.Json_error detail ->
              Error (Printf.sprintf "%s:%d: %s" path (number + 1) detail))
         lines)
  in
  match rows with
  | header :: rows -> Ok (sha256_hex text, header, rows)
  | [] -> Error (path ^ " is empty")
;;

(* Creates [path] 0600 and writes it through [f]. An existing file or link
   at [path] is refused, so the mode holds and no link is followed. A failed
   write or close is an error, so a cut file never reads as complete. *)
let write_private path f =
  match open_out_gen [ Open_wronly; Open_creat; Open_excl; Open_binary ] 0o600 path with
  | exception Sys_error detail -> Error detail
  | channel ->
    (match f channel with
     | result ->
       (match close_out channel with
        | () -> Ok result
        | exception Sys_error detail -> Error detail)
     | exception Sys_error detail ->
       close_out_noerr channel;
       Error detail)
;;

let write_row channel json =
  output_string channel (Yojson.Safe.to_string json);
  output_char channel '\n'
;;

let write_rows path rows = write_private path (fun channel -> List.iter (write_row channel) rows)

let unique_ids ids =
  let sorted = List.sort String.compare ids in
  let rec first_repeat = function
    | a :: (b :: _ as rest) -> if String.equal a b then Some a else first_repeat rest
    | [ _ ] | [] -> None
  in
  match first_repeat sorted with
  | Some id -> Error ("id " ^ id ^ " appears twice")
  | None -> Ok ()
;;
