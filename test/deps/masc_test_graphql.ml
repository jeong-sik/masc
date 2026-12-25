open Masc

type response =
  { status : Graphql_api.response_status
  ; body : string
  }

let not_given name = Printf.sprintf "this test gave the request no %s" name

(* What a test does not name, its query does not read: a reader or the Keeper
   judge raises or answers an error. The Board reader is anonymous, no
   attachment is readable and the authorization state is empty. *)
let sources
      ?(keeper_costs = fun ~window_minutes:(_ : int) -> Error (not_given "keeper_costs"))
      ?(runtime_probe = fun ~force:(_ : bool) -> failwith (not_given "runtime_probe"))
      ?(tool_series =
        fun ~since_hours:(_ : float) ~width:(_ : Tool_metrics_series.width)
          ?utc_offset_min:(_ : int option) ?tool_name:(_ : string option) () ->
          Error (not_given "tool_series"))
      ?(models_metrics =
        fun ~window_minutes:(_ : int) ~bucket_minutes:(_ : int) ->
          Error (not_given "models_metrics"))
      ?(reads_keeper = fun (_ : string) -> failwith (not_given "reads_keeper"))
      ?(keeper_turn_census = Server_keeper_waiting_inventory.keeper_turns_by_name)
      ?(board_reader = Masc_board_handlers.Board_access.Anonymous)
      ?(reads_attachment =
        fun (_ : Attachment_store.t) (_ : Attachment_store.meta) -> Ok false)
      ?(authz_state = Authz_state.empty)
      ?(observer_instance_id = Build_identity.runtime_instance_id)
      ()
  : Graphql_request_context.sources
  =
  { keeper_costs
  ; runtime_probe
  ; tool_series
  ; models_metrics
  ; reads_keeper
  ; keeper_turn_census
  ; board_reader
  ; reads_attachment
  ; authz_state
  ; observer_instance_id
  }
;;

let handle_query_http ~config ~caller ?keeper_costs ?runtime_probe ?tool_series
      ?models_metrics ?reads_keeper ?keeper_turn_census ?board_reader
      ?reads_attachment ?authz_state ?observer_instance_id ?usage_client
      ?document_id ?(allow_mutations = true) ?variables_json ?operation_name ~query ()
  =
  Graphql_api.handle_query_http
    ~config
    ~caller
    ~sources:
      (sources ?keeper_costs ?runtime_probe ?tool_series ?models_metrics ?reads_keeper
         ?keeper_turn_census ?board_reader ?reads_attachment ?authz_state
         ?observer_instance_id ())
    ?usage_client
    ?document_id
    ~allow_mutations
    ?variables_json
    ?operation_name
    ~query
    ()
;;

let handle_request_http ~config ~caller ?keeper_costs ?runtime_probe ?tool_series
      ?models_metrics ?reads_keeper ?keeper_turn_census ?board_reader
      ?reads_attachment ?authz_state ?observer_instance_id ?usage_client
      ~find_document body
  =
  Graphql_api.handle_request_http
    ~config
    ~caller
    ~sources:
      (sources ?keeper_costs ?runtime_probe ?tool_series ?models_metrics ?reads_keeper
         ?keeper_turn_census ?board_reader ?reads_attachment ?authz_state
         ?observer_instance_id ())
    ?usage_client
    ~find_document
    body
;;

let response_of_http (r : Graphql_api.http_response) =
  let body =
    match r.http_payload with
    | Response_error_body body -> body
    | Response_json json -> Yojson.Basic.to_string json
    | Response_preencoded preencoded -> preencoded.body
  in
  { status = r.http_status; body }
;;

let handle_query ~config ~caller ?keeper_costs ?runtime_probe ?tool_series
      ?models_metrics ?reads_keeper ?keeper_turn_census ?board_reader
      ?reads_attachment ?authz_state ?observer_instance_id ?allow_mutations
      ?variables_json ?operation_name ~query ()
  =
  handle_query_http ~config ~caller ?keeper_costs ?runtime_probe ?tool_series
    ?models_metrics ?reads_keeper ?keeper_turn_census ?board_reader ?reads_attachment
    ?authz_state ?observer_instance_id ?allow_mutations ?variables_json
    ?operation_name ~query ()
  |> response_of_http
;;

let handle_request ~config ~caller ?keeper_costs ?runtime_probe ?tool_series
      ?models_metrics ?reads_keeper ?keeper_turn_census ?board_reader
      ?reads_attachment ?authz_state ?observer_instance_id ~find_document body
  =
  handle_request_http ~config ~caller ?keeper_costs ?runtime_probe ?tool_series
    ?models_metrics ?reads_keeper ?keeper_turn_census ?board_reader ?reads_attachment
    ?authz_state ?observer_instance_id ~find_document body
  |> response_of_http
;;
