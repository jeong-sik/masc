open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store

(* The personal-Memory routes answer private rows, and a failed read carries
   the store's own error text. The two functions below turn a response into
   closed values here, so no body reaches a message, an incident or a toast.
   Only a refusal for another workspace keeps its own shape, for the shared
   handshake recovery. *)
let personal_memory_read ~timeout_sec t ~keeper =
  let read ~status ~body =
    Msg.Route_answered
      (Executor_http.run_cpu_if_large t ~name:"tui_json_decode" ~bytes:(String.length body)
         (fun () -> Wire_personal_memory.read_of_graphql_response ~keeper ~status ~body))
  in
  let body = Yojson.Safe.to_string (Wire_personal_memory.graphql_query_body ~keeper) in
  match
    Http_client.post_response ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~timeout_sec
      ~content_type:"application/json" ~body
      (Executor_state.current_endpoint t) ~path:Wire_personal_memory.graphql_path
  with
  | Ok response -> read ~status:response.status ~body:response.body
  | Error (Http_client.Http_error { status; body; _ }) ->
      read ~status ~body
  | Error (Http_client.Transport err) ->
      Msg.Route_answered (Error (Wire_personal_memory.Unreachable err))
  | Error (Http_client.Decode_error _) ->
      Msg.Route_answered
        (Error
           (Wire_personal_memory.Unreadable_answer
              "the response could not be read"))
  | Error
      (Http_client.Workspace_mismatch
         { expected_instance; observed_instance; message
         ; observed_workspace_sha256 = _ }) ->
      Msg.Refused_other_workspace
        { expected_instance; observed_instance; message }

let personal_memory_retraction ~wait t ~path ~body request =
  let read ~status ~body =
    Msg.Route_answered
      (Wire_personal_memory.retraction_of_response request ~status ~body)
  in
  let unanswered err =
    Msg.Route_answered
      (Wire_personal_memory.Unconfirmed
         (Wire_personal_memory.No_answer err))
  in
  match
    match
      Executor_http.post_response_for ~wait t ~body:(Yojson.Safe.to_string body)
        (Executor_state.current_endpoint t) ~path
    with
    | Ok response -> read ~status:response.status ~body:response.body
    | Error (Http_client.Http_error { status; body; _ }) ->
        read ~status ~body
    | Error (Http_client.Transport err) -> unanswered err
    | Error (Http_client.Decode_error _) ->
        Msg.Route_answered
          (Wire_personal_memory.Unconfirmed
             (Wire_personal_memory.Unreadable_receipt
                "the response could not be read"))
    | Error
        (Http_client.Workspace_mismatch
           { expected_instance; observed_instance; message
           ; observed_workspace_sha256 = _ }) ->
        Msg.Refused_other_workspace
          { expected_instance; observed_instance; message }
  with
  | answer -> answer
  (* A sent retraction is answered as a retraction whatever happens: until it
     is, the view opens no new confirmation. *)
  | exception (Eio.Cancel.Cancelled _ as ex) -> raise ex
  | exception (Io_domain.Closed as ex) -> raise ex
  | exception ex -> unanswered (Health.Other_io (Printexc.to_string ex))
