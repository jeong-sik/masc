module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module History = Task.History_page

type problem =
  | Source_changed
  | Invalid_event of { file : string; offset : int }
  | Invalid_layout of { entry : string }
  | Source_unavailable

type connection =
  { edges : History.event Graphql_relay_connection.edge list
  ; page_info : Graphql_relay_connection.page_info
  ; problem : problem option
  }

type refusal =
  | Negative_first
  | Not_a_history_cursor
  | Not_a_history_task

let refusal_message = function
  | Negative_first -> "Task.history first must be a non-negative integer"
  | Not_a_history_cursor -> "Task.history after is not a cursor of a Task history"
  | Not_a_history_task -> "Task.history cannot read a task id that is blank or padded"
;;

(* A store failure stops this page and the client shows it next to the edges
   it already holds. The other two errors mean the request named no history
   this field can read. *)
let problem_of_error : History.error -> (problem, refusal) result = function
  | History.Source_changed -> Ok Source_changed
  | History.Invalid_event { file; offset } -> Ok (Invalid_event { file; offset })
  | History.Invalid_layout { entry } -> Ok (Invalid_layout { entry })
  | History.Source_unavailable -> Ok Source_unavailable
  | History.Invalid_cursor -> Error Not_a_history_cursor
  | History.Invalid_request -> Error Not_a_history_task
;;

(* The read goes forward only, so there is never a previous page to report. *)
let connection_of_events ~has_next_page (events : History.event list) : connection =
  let edges =
    List.map
      (fun (event : History.event) ->
        { Graphql_relay_connection.node = event
        ; cursor = History.cursor_to_string event.after
        })
      events
  in
  let cursor_of = function
    | [] -> None
    | (edge : History.event Graphql_relay_connection.edge) :: _ -> Some edge.cursor
  in
  { edges
  ; page_info =
      { has_next_page
      ; has_previous_page = false
      ; start_cursor = cursor_of edges
      ; end_cursor = cursor_of (List.rev edges)
      }
  ; problem = None
  }
;;

let stopped problem =
  { (connection_of_events ~has_next_page:false []) with problem = Some problem }
;;

let read ~(config : Workspace.config) ~task_id ~first ~after =
  if first < 0
  then Error Negative_first
  else (
    let cursor =
      match after with
      | None -> Ok None
      | Some text -> Result.map Option.some (History.cursor_of_string text)
    in
    let events max_events =
      Result.bind cursor (fun cursor ->
        History.read ~config ~task_id ~max_events ?cursor ())
      |> Result.map (fun (page : History.page) -> page.events)
    in
    let failed error = Result.map stopped (problem_of_error error) in
    (* The event past [first] only shows that another page exists; its edge
       comes with that page. A GraphQL Int is 32-bit, so [first + 1] does not
       overflow. *)
    match events (first + 1) with
    | Ok found ->
      let has_next_page = List.compare_length_with found first > 0 in
      Ok (connection_of_events ~has_next_page (List.take first found))
    | Error error when first = 0 ->
      (* A page of no events only looks ahead; there is no smaller read. *)
      failed error
    | Error _ ->
      (* What cannot be read may lie past this page, which then does not need
         it: a full page says there is more, and the next page reads on from
         its last event. A page this read cannot fill holds only the
         problem. *)
      (match events first with
       | Ok found ->
         let full = List.compare_length_with found first = 0 in
         Ok (connection_of_events ~has_next_page:full found)
       | Error error -> failed error))
;;

let source_name = function
  | History.Activity -> "ACTIVITY"
  | History.Audit -> "AUDIT"
;;

let connection_typ ~page_info_typ =
  let source_typ =
    Schema.enum "TaskHistorySource"
      ~values:
        (List.map
           (fun source -> Schema.enum_value (source_name source) ~value:source)
           History.sources)
  in
  let event_typ =
    Schema.obj "TaskHistoryEvent"
      ~fields:
        [ Schema.field "source" ~typ:(Schema.non_null source_typ) ~args:Arg.[]
            ~resolve:(fun _ (e : History.event) -> e.source)
        ; Schema.field "file" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : History.event) -> e.file)
        ; Schema.field "offset" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (e : History.event) -> e.offset)
        ; Schema.field "eventJson" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : History.event) -> Yojson.Safe.to_string e.row)
        ]
  in
  let edge_typ =
    Schema.obj "TaskHistoryEdge"
      ~fields:
        [ Schema.field "cursor" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : History.event Graphql_relay_connection.edge) -> e.cursor)
        ; Schema.field "node" ~typ:(Schema.non_null event_typ) ~args:Arg.[]
            ~resolve:(fun _ (e : History.event Graphql_relay_connection.edge) -> e.node)
        ]
  in
  (* A union member needs one field. [detail] keeps the error code the REST
     page answers with; a client tells the members apart by __typename. *)
  let detail_only name detail =
    Schema.obj name
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ () -> detail)
        ]
  in
  let invalid_event_typ =
    Schema.obj "TaskHistoryInvalidEvent"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (_ : string * int) -> "task_history_invalid_event")
        ; Schema.field "file" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ ((file, _) : string * int) -> file)
        ; Schema.field "offset" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ ((_, offset) : string * int) -> offset)
        ]
  in
  let invalid_layout_typ =
    Schema.obj "TaskHistoryInvalidLayout"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (_ : string) -> "task_history_invalid_layout")
        ; Schema.field "entry" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (entry : string) -> entry)
        ]
  in
  let problem_typ = Schema.union "TaskHistoryProblem" in
  let as_source_changed =
    Schema.add_type problem_typ
      (detail_only "TaskHistorySourceChanged" "task_history_source_changed")
  in
  let as_invalid_event = Schema.add_type problem_typ invalid_event_typ in
  let as_invalid_layout = Schema.add_type problem_typ invalid_layout_typ in
  let as_unavailable =
    Schema.add_type problem_typ
      (detail_only "TaskHistoryUnavailable" "task_history_unavailable")
  in
  let wrap_problem = function
    | Source_changed -> as_source_changed ()
    | Invalid_event { file; offset } -> as_invalid_event (file, offset)
    | Invalid_layout { entry } -> as_invalid_layout entry
    | Source_unavailable -> as_unavailable ()
  in
  Schema.obj "TaskHistoryConnection"
    ~fields:
      [ Schema.field "edges"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null edge_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : connection) -> c.edges)
      ; Schema.field "pageInfo" ~typ:(Schema.non_null page_info_typ) ~args:Arg.[]
          ~resolve:(fun _ (c : connection) -> c.page_info)
      ; Schema.field "problem" ~typ:problem_typ ~args:Arg.[]
          ~resolve:(fun _ (c : connection) -> Option.map wrap_problem c.problem)
      ]
;;
