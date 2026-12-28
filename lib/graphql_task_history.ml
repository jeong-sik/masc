open Result.Syntax
module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Relay = Graphql_relay_connection

type cursor_key =
  { position : Task.History.position option
  ; older : int
  }

type change =
  { key : cursor_key
  ; row : Yojson.Safe.t
  }

type connection =
  { page : change Relay.connection
  ; unreadable_rows : int
  }

let ordinal text =
  match int_of_string_opt text with
  | Some n when n >= 0 && String.equal (string_of_int n) text -> Some n
  | Some _ | None -> None
;;

let decode_key text =
  match String.split_on_char ':' text with
  | [ day; index ] ->
    (match Dated_jsonl.Layout.parse_date day, ordinal index with
     | Some _, Some ordinal -> Some { position = Some { day; ordinal }; older = 0 }
     | _ -> None)
  | [ legacy ] -> Option.map (fun older -> { position = None; older }) (ordinal legacy)
  | _ -> None
;;

(* A recovered ledger write can add a row to an older day. A position within
   the original day continues to identify the same change after that write. *)
let cursor_codec : cursor_key Relay.key_codec =
  { prefix = "TaskHistory"
  ; encode_key = (fun key ->
      match key.position with
      | Some { day; ordinal } -> day ^ ":" ^ string_of_int ordinal
      | None -> string_of_int key.older)
  ; decode_key =
      (fun raw ->
        match decode_key raw with
        | Some key -> Ok key
        | None -> Error "not a place in a Task's history")
  ; equal_key = (fun a b ->
      match a.position, b.position with
      | Some a, Some b -> a = b
      | _ -> Int.equal a.older b.older)
  ; compare_key = (fun a b ->
      match a.position, b.position with
      | Some a, Some b ->
        let day_order = String.compare b.day a.day in
        if day_order = 0 then Int.compare b.ordinal a.ordinal else day_order
      | _ -> Int.compare b.older a.older)
  }
;;

let read ~config ~task_id ~first ~after =
  let* asked = Relay.prepare_keyset ~codec:cursor_codec ~first ?after () in
  let+ changes, unreadable_rows =
    Task.History.read_with_positions config ~task_id
    |> Result.map_error (fun error ->
      Log.Server.error "Task.history: %s" (Dated_jsonl.read_error_to_string error);
      "the Task ledger could not be read")
  in
  let count = List.length changes in
  { page =
      List.mapi (fun newer { Task.History.position; row } ->
        { key = { position = Some position; older = count - 1 - newer }; row }) changes
      |> Relay.apply_keyset asked ~key_of:(fun change -> change.key)
  ; unreadable_rows
  }
;;

let connection_typ ~page_info_typ =
  let change_typ =
    Schema.obj "TaskHistoryEvent"
      ~fields:
        [ Schema.field "eventJson" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ change -> Yojson.Safe.to_string change.row)
        ]
  in
  Schema.obj "TaskHistoryConnection"
    ~fields:
      (Graphql_relay_fields.page_fields
         ~edge_typ:(Graphql_relay_fields.edge ~prefix:"TaskHistory" change_typ)
         ~page_info_typ
         ~edges:(fun connection -> connection.page.edges)
         ~page_info:(fun connection -> connection.page.page_info)
       @ [ Schema.field "unreadableRows"
             ~doc:
               "Rows of the Task ledger that are not JSON. Such a row may be a \
                change of this Task."
             ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
             ~resolve:(fun _ connection -> connection.unreadable_rows)
         ])
;;
