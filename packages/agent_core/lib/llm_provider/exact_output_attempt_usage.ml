(* The answering API permits partially populated usage objects and normalizes
   missing fields. A subtotal needs evidence for both of the counts it adds. *)
let parse ?generation_dispatch ?(http_status = 200) ~http_codec ~provider_kind body =
  let project json response =
    Complete_sync.foreground_response ~http_codec ~http_status
      ~shared:(Option.is_some generation_dispatch) json response,
    Provider_http_codec.Token_usage.subtotal response in
  match Complete_sync.parse_sync_response_projected ?generation_dispatch ~http_status ~http_codec
          ~provider_kind ~project body with
  | Ok ((Ok response, usage), lifecycle) -> Ok ((response, usage), lifecycle)
  | Ok ((Error error, usage), lifecycle) -> Error (error, lifecycle, usage)
  | Error (error, lifecycle) -> Error (error, lifecycle, None)
;;
