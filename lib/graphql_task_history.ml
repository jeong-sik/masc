open Result.Syntax
module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Relay = Graphql_relay_connection

type change =
  { older : int
  ; row : Yojson.Safe.t
  }

type connection =
  { page : change Relay.connection
  ; unreadable_rows : int
  }

(* A change's cursor is how many changes of the Task are older, so a change
   recorded between two pages moves no cursor. *)
let cursor_codec : int Relay.key_codec =
  { prefix = "TaskHistory"
  ; encode_key = string_of_int
  ; decode_key =
      (fun raw ->
        match int_of_string_opt raw with
        | Some older when older >= 0 && String.equal (string_of_int older) raw -> Ok older
        | Some _ | None -> Error "not a place in a Task's history")
  ; equal_key = Int.equal
  ; compare_key = (fun a b -> Int.compare b a)
  }
;;

let read ~config ~task_id ~first ~after =
  let* asked = Relay.prepare_keyset ~codec:cursor_codec ~first ?after () in
  let+ { Task.History.changes; unreadable_rows } =
    Task.History.read config ~task_id
    |> Result.map_error (fun error ->
      Log.Server.error "Task.history: %s" (Dated_jsonl.read_error_to_string error);
      "the Task ledger could not be read")
  in
  let count = List.length changes in
  { page =
      List.mapi (fun newer row -> { older = count - 1 - newer; row }) changes
      |> Relay.apply_keyset asked ~key_of:(fun change -> change.older)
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
