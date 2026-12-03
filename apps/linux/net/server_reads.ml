open Masc_desktop_chat

type failure =
  | Token_refused
  | No_answer of Chat_operation.interruption
  | Refused of int
  | Unreadable of string
  | Raised of string

type roster = {
  rows : Keeper_chat_wire_t.keeper_roster_row list;
  unreadable : Keeper_chat_wire_t.keeper_roster_unreadable_row list;
}

let roster_path = [ "api"; "v1"; "gate"; "keepers" ]
let history_path ~keeper = [ "api"; "v1"; "keepers"; keeper; "chat"; "history"; "page" ]
let history_page_limit = 40
let whoami_path = [ "api"; "v1"; "auth"; "whoami" ]

(* The key the server writes on a roster item it could not read. *)
let unreadable_roster_key = "effective_meta_error"
let items_key = "items"

let json_kind : Yojson.Safe.t -> string = function
  | `Null -> "null"
  | `Bool _ -> "a boolean"
  | `Int _ | `Intlit _ | `Float _ -> "a number"
  | `String _ -> "a string"
  | `List _ -> "a list"
  | `Assoc _ -> "an object"

(* atdgen's readers read one value and ignore what follows it; Yojson's
   from_string takes exactly one, so a body with junk after it is refused. *)
let one_value body =
  match Yojson.Safe.from_string body with
  | json -> Ok json
  | exception Yojson.Json_error message -> Error message

let read reader json =
  match reader (Yojson.Safe.to_string json) with
  | value -> Ok value
  | exception Atdgen_runtime.Oj_run.Error message -> Error message
  | exception Yojson.Json_error message -> Error message

let roster_of_items items =
  List.fold_left
    (fun acc item ->
      Result.bind acc (fun roster ->
          match item with
          | `Assoc fields when List.mem_assoc unreadable_roster_key fields ->
            read Keeper_chat_wire_j.keeper_roster_unreadable_row_of_string item
            |> Result.map (fun row -> { roster with unreadable = roster.unreadable @ [ row ] })
          | `Assoc _ ->
            read Keeper_chat_wire_j.keeper_roster_row_of_string item
            |> Result.map (fun row -> { roster with rows = roster.rows @ [ row ] })
          | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as other ->
            Error (Printf.sprintf "a roster item is %s, not an object" (json_kind other))))
    (Ok { rows = []; unreadable = [] })
    items

let roster_of_body body =
  Result.bind (one_value body) (function
    | `Assoc fields -> (
      match List.filter (fun (name, _) -> name = items_key) fields with
      | [ (_, `List items) ] -> roster_of_items items
      | [ (_, other) ] -> Error (Printf.sprintf "items is %s, not a list" (json_kind other))
      | [] -> Error "the roster has no items"
      | _ :: _ :: _ -> Error "the roster has items more than once")
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as other ->
      Error (Printf.sprintf "the roster is %s, not an object" (json_kind other)))

let history_page_of_body body = Result.bind (one_value body) (read Keeper_chat_wire_j.keeper_chat_history_page_of_string)

let principal_of_body body =
  Result.bind (one_value body) (read Whoami_j.whoami_of_string)
  |> Result.map (fun (whoami : Whoami_t.whoami) -> whoami.principal)

let get_value env ~timeout_s server target of_body =
  match Http_exchange.get env server ~timeout_s target with
  | Error why -> Error (No_answer why)
  | Ok (status, body) -> (
    match Http_answer.of_status status with
    | Success -> Result.map_error (fun message -> Unreadable message) (of_body body)
    | Unauthorized -> Error Token_refused
    | Unavailable -> Error (No_answer (Unavailable status))
    | Refused -> Error (Refused status))

(* Http_exchange lets an exception raised while a connection closes reach
   its caller. Left to fly, it would fail the worker's switch and stop
   every other read and run with the window still up. *)
let catching read =
  match read () with
  | result -> result
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception error -> Error (Raised (Printexc.to_string error))

let roster env ~timeout_s server =
  catching @@ fun () ->
  get_value env ~timeout_s server
    (Http_exchange.target server ~query:[ ("detailed", "false") ] roster_path)
    roster_of_body

let history_page env ~timeout_s server ~keeper ~cursor =
  let query =
    ("limit", string_of_int history_page_limit)
    :: (match cursor with Some cursor -> [ ("cursor", cursor) ] | None -> [])
  in
  catching @@ fun () ->
  get_value env ~timeout_s server (Http_exchange.target server ~query (history_path ~keeper)) history_page_of_body

let whoami env ~timeout_s server =
  catching @@ fun () -> get_value env ~timeout_s server (Http_exchange.target server whoami_path) principal_of_body
