module Laws = Radio_web_laws

type pieces = { low : int; high : int; read : low:int -> high:int -> string option; begins : unit -> bool }
type body = Whole of string | Pieces of pieces | Stream of ((string -> unit) -> unit)
type t = { status : int; headers : (string * string) list; body : body }

let json ?(status = 200) value =
  let headers = [ "Content-Type", "application/json; charset=utf-8" ] in
  { status; headers; body = Whole (Yojson.Safe.to_string value) }

let problem status why = json ~status (`Assoc [ "error", `String why ])
let nothing_here = problem 404 "Nothing here"
let trouble = problem 500 "Something went wrong here"

let own ~warn result = Result.map_error (fun why -> warn why; trouble) result
let either = function Ok reply | Error reply -> reply

let done_ = { status = 204; headers = []; body = Whole "" }

(* -- Recordings. -- *)

(* More digits than any recording has bytes. *)
let most_digits = 18

(* An end that is not given is [None]. *)
let number text =
  let decimal = String.for_all (function '0' .. '9' -> true | _ -> false) text in
  if not decimal || String.length text > most_digits then Error ()
  else if text = "" then Ok None
  else Option.to_result ~none:() (Option.map Option.some (int_of_string_opt text))

let asked range =
  match Option.map (String.split_on_char '-') (Radio_station.Text.after "bytes=" (String.trim range)) with
  | Some [ low; high ] ->
    (match number low, number high with
     | Ok low, Ok high -> Some (low, high)
     | (Ok _ | Error ()), _ -> None)
  | Some _ | None -> None

let recording ?(begins = fun () -> true) ~range ~total ~mime read =
  let headers = [ "Accept-Ranges", "bytes"; "Cache-Control", "no-store" ] in
  let pieces status more (low, high) =
    { status; headers = (("Content-Type", mime) :: more) @ headers; body = Pieces { low; high; read; begins } } in
  match range with
  | None | Some "" -> Option.fold (Laws.part total (Some 0) None) ~none:nothing_here ~some:(pieces 200 [])
  | Some range ->
    (match Option.bind (asked range) (fun (low, high) -> Laws.part total low high) with
     | Some (low, high) ->
       pieces 206 [ "Content-Range", Printf.sprintf "bytes %d-%d/%d" low high total ] (low, high)
     | None ->
       { status = 416; headers = ("Content-Range", Printf.sprintf "bytes */%d" total) :: headers; body = Whole "" })
