(* Projection rebuilds message records between requests. Equal copies share
   their measurements and resolved wire messages, including the original
   JSON float encodings. *)
module Message_measurement_cache = Hashtbl.Make (Keeper_message_wire_value)

let memoize_message_measurement measure =
  let cache = Message_measurement_cache.create 128 in
  fun message ->
    match Message_measurement_cache.find_opt cache message with
    | Some bytes -> bytes
    | None ->
      let bytes = measure message in
      Message_measurement_cache.add cache message bytes;
      bytes
;;

(* The Agent Core history encoder reads the message alone, so a Keeper's
   sizes under it hold from one attempt to the next
   ([Keeper_message_measurement_memo]). The wire encoder reads the provider
   config and keeps the attempt memo above. *)
let history_measurement =
  Keeper_message_measurement_memo.encoder
    ~budget:Keeper_message_measurement_memo.process_budget
    ~max_retained_bytes:Keeper_message_measurement_memo.per_keeper_retained_bytes
    Keeper_context_core.message_measurer
;;

(* Model-input projection walks the durable message history and encodes every
   candidate it measures. Live Keeper checkpoints carry tens of thousands of
   messages, so doing that work on the main Eio domain starves unrelated HTTP
   fibers even though no provider call has started yet. The server installs a
   shared CPU-weighted [Domain_pool]; non-Eio/unit callers retain the typed
   inline fallback owned by [Domain_pool_ref]. *)
let offload_model_input_cpu f =
  let work = Schema_observation.capture (fun () ->
    Schema_observation.measure ~site:Worker_work f)
  in
  Schema_observation.measure ~site:Worker_queue_and_await
    (fun () -> Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ work)

(* The request bytes that are not conversation history, measured with the
   same encoder as the history: tool schemas and the system prompt. Charged
   against the window before any atom is considered. *)
let declared_request_reserve_bytes ~system_prompt ~tools =
  let tool_schema_bytes =
    Schema_observation.with_site Reserve_encode (fun () ->
      List.fold_left
        (fun acc tool ->
           acc
           + Agent_core.Tool.wire_bytes_of_schema tool.Agent_core.Tool.schema)
        0
        tools)
  in
  let system_prompt_bytes =
    String.length (Yojson.Safe.to_string (`String system_prompt))
  in
  tool_schema_bytes + system_prompt_bytes
;;

(* One conversion per message per attempt: the requests of an attempt carry
   mostly the same history, and resolving a [Stored] block reads and checks
   its blob. Keyed like [Message_measurement_cache]. *)
let memoize_wire_message media_store =
  let cache = Message_measurement_cache.create 128 in
  fun message ->
    match Message_measurement_cache.find_opt cache message with
    | Some wire -> Ok wire
    | None ->
      Result.map
        (fun wire ->
           Message_measurement_cache.add cache message wire;
           wire)
        (Agent_core.History.to_wire_message media_store message)
;;
