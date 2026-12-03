type complete_fn =
  sw:Eio.Switch.t ->
  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  config:Llm_provider.Provider_config.t ->
  messages:Llm_provider.Types.message list ->
  ?tools:Yojson.Safe.t list ->
  unit ->
  (Agent_core.Types.api_response, Llm_provider.Http_client.http_error) result

(* A non-streaming call shows no progress until it completes, and a call made
   from inside a tool is outside the attempt watchdog's view
   ([Keeper_turn_driver_try_provider.attempt_stalled] exempts a tool in
   flight), so this boundary bounds the call itself. The keeper's no-progress
   threshold bounds the whole call, the wait for the binding's admission
   permit included: a call queued behind another keeper's stream makes no
   progress either. A declared body deadline bounds the round trip inside
   it, so the narrower of the two fires and names its own setting. The
   threshold is always set (the operator's value or the failsafe floor), so
   every sub-call has a bound. *)
let complete ?override ~sw ~net ~clock ~config ~messages ?tools () =
  match override with
  | Some complete -> complete ~sw ~net ~clock ~config ~messages ?tools ()
  | None ->
    (Llm_provider.Complete.complete
      ~sw
      ~net
      ~clock
      ?body_timeout_s:(Keeper_runtime_resolved.body_timeout_override_sec ())
      ~call_timeout_s:(Keeper_runtime_resolved.provider_call_deadline_sec ())
      ~config
      ~messages
      ?tools
      ()).Llm_provider.Completion_outcome.result
;;

type 'refusal deferred_error =
  | Preparation_refused of 'refusal
  | Before_transport of Llm_provider.Http_client.http_error
  | Call_failed of Llm_provider.Http_client.http_error

let complete_image_after_admission
      ?(override : complete_fn option) ~sw ~net ~clock ~config ~prepare () =
  let open Llm_provider in
  let native =
    Complete.make_http_transport ~sw ~net ~clock
      ?body_timeout_s:(Keeper_runtime_resolved.body_timeout_override_sec ()) ()
  in
  let preparation = ref None in
  let invoke_sync (request : Llm_transport.completion_request) =
    match prepare () with
    | Error refusal ->
      preparation := Some (Error refusal);
      Completion_outcome.before_serialization
        { Llm_transport.response = Error (Http_client.AcceptRejected { reason = "image request preparation refused" })
        ; latency_ms = None }
    | Ok (options, messages, receipt) ->
      preparation := Some (Ok receipt);
      let config = { request.config with Provider_config.output_media = Some options } in
      match override with
      | None -> native.invoke_sync { request with config; messages }
      | Some complete ->
        Completion_outcome.before_serialization
          { Llm_transport.response = complete ~sw ~net ~clock ~config ~messages ()
          ; latency_ms = None }
  in
  let transport = { native with invoke_sync } in
  (* Complete owns the permit and whole-call deadline. Only the prepared
     request passed from invoke_sync reaches the native transport. *)
  let outcome =
    Complete.complete ~sw ~net ~clock ~transport ~config ~messages:[]
      ~call_timeout_s:(Keeper_runtime_resolved.provider_call_deadline_sec ()) ()
  in
  match !preparation, outcome.Completion_outcome.result with
  | Some (Error refusal), _ -> Error (Preparation_refused refusal)
  | Some (Ok receipt), Ok response -> Ok (response, receipt)
  | Some (Ok _), Error error -> Error (Call_failed error)
  | None, Error error -> Error (Before_transport error)
  | None, Ok _ ->
    Error (Before_transport (Http_client.AcceptRejected { reason = "image request was not prepared" }))
;;
