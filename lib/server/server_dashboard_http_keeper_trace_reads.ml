(* See server_dashboard_http_keeper_trace_reads.mli. *)

module Http = Http_server_eio

let error_json error =
  `Assoc [ "error", `String (Keeper_raw_trace_reader.read_error_to_string error) ]
;;

(* A listing opens every turn file of the Keeper and one turn is read and
   parsed whole, so the read, the JSON and its text are one worker job. *)
let respond_read ~name req reqd read =
  Http.Response.json_value_of_work ~request:req (Pool_work.cpu ~name read) reqd
;;

let refuse_query detail reqd =
  Http.Response.json_value ~status:`Bad_request (`Assoc [ "error", `String detail ]) reqd
;;

let handle_raw_traces_get state req reqd name =
  (* The turn record already carries a raw_trace_run_ref naming this file;
     until now nothing served it, so the pointer reached the dashboard type
     and the content had no route. Listing is separate from reading because a
     turn file runs to hundreds of records and an operator picks one first. *)
  match Server_utils.int_query_param req "limit" ~default:25 with
  | Error detail -> refuse_query detail reqd
  | Ok limit ->
  let limit = limit |> max 1 |> min 200 in
  let config = Mcp_server.workspace_config state in
  respond_read ~name:__FUNCTION__ req reqd (fun () ->
    match Keeper_raw_trace_reader.list_turns ~config ~keeper:name ~limit with
    | Error error -> `Bad_request, error_json error
    | Ok turns ->
      ( `OK
      , `Assoc
          [ "keeper", `String name
          ; "count", `Int (List.length turns)
          ; ( "turns"
            , `List (List.map Keeper_raw_trace_reader.turn_summary_to_json turns) )
          ; "dashboard_surface", `String "/api/v1/keepers/:name/raw-traces"
          ] ))
;;

let handle_raw_trace_get state req reqd name =
  (* One turn's records. [file] is a handle from the listing, never a path;
     the reader rejects anything that could leave the keeper's directory
     rather than normalizing it. *)
  let page =
    let open Result.Syntax in
    let* offset = Server_utils.int_query_param req "offset" ~default:0 in
    let+ limit = Server_utils.int_query_param req "limit" ~default:200 in
    max 0 offset, limit |> max 1 |> min 2000
  in
  match page with
  | Error detail -> refuse_query detail reqd
  | Ok (offset, limit) ->
  (* A missing [file] is a caller that named no turn. Defaulting it to the
     empty string would route that request into the reader's file-name
     validation and report it as an invalid name, which describes a different
     mistake than the one made. *)
  match Server_utils.query_param req "file" with
  | None ->
    Http.Response.json_value ~status:`Bad_request
      (`Assoc [ "error", `String "file is required; list turns at /raw-traces" ])
      reqd
  | Some file ->
    let config = Mcp_server.workspace_config state in
    respond_read ~name:__FUNCTION__ req reqd (fun () ->
      match Keeper_raw_trace_reader.read_turn ~config ~keeper:name ~file ~offset ~limit with
      | Error (Keeper_raw_trace_reader.No_such_turn _ as error) ->
        `Not_found, error_json error
      | Error
          ((Keeper_raw_trace_reader.Unknown_keeper _
           | Keeper_raw_trace_reader.Invalid_file_name _
           | Keeper_raw_trace_reader.Invalid_trace_record _
           | Keeper_raw_trace_reader.Read_failed _) as error) ->
        `Bad_request, error_json error
      | Ok records ->
        ( `OK
        , match Keeper_raw_trace_reader.turn_records_to_json records with
          | `Assoc fields ->
            `Assoc
              (("keeper", `String name)
               :: ("dashboard_surface", `String "/api/v1/keepers/:name/raw-trace")
               :: fields)
          | json -> json ))
;;
