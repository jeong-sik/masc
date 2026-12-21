type batch_reducer =
  | Collect_all
  | Summarize_digest
  | First_error_abort

type morphism_spec =
  | Anything_as_tool of {
      adapter_id : string;
      endpoint_uri : string;
      read_only : bool;
    }
  | Keeper_as_tool of {
      target_keeper_id : string;
      corporation_id : string;
      max_turn_budget : int;
      max_token_budget : int;
    }
  | Async_as_tool of {
      queue_lane : string;
      poll_interval_ms : int;
      ttl_sec : int;
    }
  | Batch_as_tool of {
      max_concurrency : int;
      chunk_size : int;
      reducer : batch_reducer;
    }
  | Memory_as_tool of {
      default_max_hops : int;
      include_contradictions : bool;
    }

type tool_descriptor = {
  tool_name : string;
  summary_one_line : string;
  lazy_schema : bool;
  spec : morphism_spec;
  json_schema : Yojson.Safe.t Lazy.t;
}

let reducer_to_string = function
  | Collect_all -> "collect_all"
  | Summarize_digest -> "summarize_digest"
  | First_error_abort -> "first_error_abort"

let schema_for_spec = function
  | Anything_as_tool { adapter_id; endpoint_uri; read_only } ->
      `Assoc
        [
          ("type", `String "object");
          ("x_morphism", `String "anything_as_tool");
          ("x_adapter_id", `String adapter_id);
          ("x_endpoint_uri", `String endpoint_uri);
          ("x_read_only", `Bool read_only);
          ( "properties",
            `Assoc
              [
                ("payload", `Assoc [ ("type", `String "object") ]);
              ] );
          ("required", `List [ `String "payload" ]);
        ]
  | Keeper_as_tool
      { target_keeper_id; corporation_id; max_turn_budget; max_token_budget } ->
      `Assoc
        [
          ("type", `String "object");
          ("x_morphism", `String "keeper_as_tool");
          ("x_target_keeper", `String target_keeper_id);
          ("x_corporation", `String corporation_id);
          ("x_max_turn_budget", `Int max_turn_budget);
          ("x_max_token_budget", `Int max_token_budget);
          ( "properties",
            `Assoc
              [
                ("objective", `Assoc [ ("type", `String "string") ]);
                ("evidence_uris", `Assoc [ ("type", `String "array") ]);
              ] );
          ("required", `List [ `String "objective" ]);
        ]
  | Async_as_tool { queue_lane; poll_interval_ms; ttl_sec } ->
      `Assoc
        [
          ("type", `String "object");
          ("x_morphism", `String "async_as_tool");
          ("x_queue_lane", `String queue_lane);
          ("x_poll_interval_ms", `Int poll_interval_ms);
          ("x_ttl_sec", `Int ttl_sec);
          ( "properties",
            `Assoc
              [
                ( "op",
                  `Assoc
                    [
                      ("type", `String "string");
                      ( "enum",
                        `List
                          [
                            `String "submit";
                            `String "poll";
                            `String "cancel";
                          ] );
                    ] );
                ("handle_id", `Assoc [ ("type", `String "string") ]);
              ] );
          ("required", `List [ `String "op" ]);
        ]
  | Batch_as_tool { max_concurrency; chunk_size; reducer } ->
      `Assoc
        [
          ("type", `String "object");
          ("x_morphism", `String "batch_as_tool");
          ("x_max_concurrency", `Int max_concurrency);
          ("x_chunk_size", `Int chunk_size);
          ("x_reducer", `String (reducer_to_string reducer));
          ( "properties",
            `Assoc
              [
                ("items", `Assoc [ ("type", `String "array") ]);
              ] );
          ("required", `List [ `String "items" ]);
        ]
  | Memory_as_tool { default_max_hops; include_contradictions } ->
      `Assoc
        [
          ("type", `String "object");
          ("x_morphism", `String "memory_as_tool");
          ("x_default_max_hops", `Int default_max_hops);
          ("x_include_contradictions", `Bool include_contradictions);
          ( "properties",
            `Assoc
              [
                ("root_id", `Assoc [ ("type", `String "string") ]);
                ("max_hops", `Assoc [ ("type", `String "integer") ]);
                ("valid_at", `Assoc [ ("type", `String "integer") ]);
                ("observed_at", `Assoc [ ("type", `String "integer") ]);
              ] );
          ("required", `List [ `String "root_id" ]);
        ]

let validate_spec = function
  | Anything_as_tool { adapter_id; endpoint_uri; read_only = _ } ->
      if String.length (String.trim adapter_id) = 0 then
        Error "adapter_id must not be empty"
      else if String.length (String.trim endpoint_uri) = 0 then
        Error "endpoint_uri must not be empty"
      else Ok ()
  | Keeper_as_tool
      { target_keeper_id; corporation_id; max_turn_budget; max_token_budget } ->
      if String.length (String.trim target_keeper_id) = 0 then
        Error "target_keeper_id must not be empty"
      else if String.length (String.trim corporation_id) = 0 then
        Error "corporation_id must not be empty"
      else if max_turn_budget <= 0 || max_token_budget <= 0 then
        Error "max_turn_budget and max_token_budget must be > 0"
      else Ok ()
  | Async_as_tool { queue_lane; poll_interval_ms; ttl_sec } ->
      if String.length (String.trim queue_lane) = 0 then
        Error "queue_lane must not be empty"
      else if poll_interval_ms <= 0 || ttl_sec <= 0 then
        Error "poll_interval_ms and ttl_sec must be > 0"
      else Ok ()
  | Batch_as_tool { max_concurrency; chunk_size; reducer = _ } ->
      if max_concurrency <= 0 || chunk_size <= 0 then
        Error "max_concurrency and chunk_size must be > 0"
      else Ok ()
  | Memory_as_tool { default_max_hops; include_contradictions = _ } ->
      if default_max_hops < 0 || default_max_hops > 8 then
        Error "default_max_hops must be in [0, 8]"
      else Ok ()

let synthesize_descriptor ~tool_name ~summary_one_line ~lazy_schema spec =
  let name = String.trim tool_name in
  let summary = String.trim summary_one_line in
  if String.length name = 0 then Error "tool_name must not be empty"
  else if String.length summary = 0 || String.contains summary '\n' then
    Error "summary_one_line must be a non-empty single line"
  else
    match validate_spec spec with
    | Error _ as err -> err
    | Ok () ->
        Ok
          {
            tool_name = name;
            summary_one_line = summary;
            lazy_schema;
            spec;
            json_schema =
              (if lazy_schema then lazy (schema_for_spec spec)
               else Lazy.from_val (schema_for_spec spec));
          }

type async_state =
  | Async_pending of { queued_at_ms : int64 }
  | Async_running of {
      started_at_ms : int64;
      progress_bps : int;
    }
  | Async_settled of {
      completed_at_ms : int64;
      digest_json : Yojson.Safe.t;
    }
  | Async_cancelled of { reason : string }

type async_handle = {
  handle_id : string;
  owner_keeper_id : string;
  tool_name : string;
  state : async_state;
}

let create_async_handle ~handle_id ~owner_keeper_id ~tool_name ~queued_at_ms =
  {
    handle_id;
    owner_keeper_id;
    tool_name;
    state = Async_pending { queued_at_ms };
  }

let transition_async_handle (h : async_handle) next_state =
  match (h.state, next_state) with
  | Async_settled _, _ ->
      Error "cannot transition an already settled async handle"
  | Async_cancelled _, _ ->
      Error "cannot transition an already cancelled async handle"
  | Async_running _, Async_pending _ ->
      Error "cannot regress running async handle back to pending"
  | (Async_pending _ | Async_running _), next -> Ok { h with state = next }

type 'a batch_plan = {
  total_items : int;
  chunk_size : int;
  max_concurrency : int;
  chunks : 'a list list;
}

let chunk_list size items =
  let rec loop current current_count acc = function
    | [] ->
        let acc =
          if current = [] then acc else List.rev current :: acc
        in
        List.rev acc
    | x :: xs ->
        if current_count >= size then
          loop [ x ] 1 (List.rev current :: acc) xs
        else loop (x :: current) (current_count + 1) acc xs
  in
  loop [] 0 [] items

let plan_batch ~chunk_size ~max_concurrency items =
  if chunk_size <= 0 then Error "chunk_size must be > 0"
  else if max_concurrency <= 0 then Error "max_concurrency must be > 0"
  else
    Ok
      {
        total_items = List.length items;
        chunk_size;
        max_concurrency;
        chunks = chunk_list chunk_size items;
      }

let execute_batch_pure ~reducer ~worker (plan : 'a batch_plan) =
  let flat_items = List.concat plan.chunks in
  match reducer with
  | First_error_abort ->
      let rec loop acc = function
        | [] ->
            Ok
              (`Assoc
                 [
                   ("reducer", `String "first_error_abort");
                   ("total_items", `Int plan.total_items);
                   ("results", `List (List.rev acc));
                 ])
        | item :: rest ->
            (match worker item with
             | Ok res -> loop (res :: acc) rest
             | Error msg -> Error msg)
      in
      loop [] flat_items
  | Collect_all ->
      let oks, errs =
        List.fold_left
          (fun (ok_acc, err_acc) item ->
            match worker item with
            | Ok v -> (v :: ok_acc, err_acc)
            | Error e -> (ok_acc, `String e :: err_acc))
          ([], [])
          flat_items
      in
      Ok
        (`Assoc
           [
             ("reducer", `String "collect_all");
             ("total_items", `Int plan.total_items);
             ("succeeded", `Int (List.length oks));
             ("failed", `Int (List.length errs));
             ("results", `List (List.rev oks));
             ("errors", `List (List.rev errs));
           ])
  | Summarize_digest ->
      let ok_count, err_count =
        List.fold_left
          (fun (ok_c, err_c) item ->
            match worker item with
            | Ok _ -> (ok_c + 1, err_c)
            | Error _ -> (ok_c, err_c + 1))
          (0, 0)
          flat_items
      in
      Ok
        (`Assoc
           [
             ("reducer", `String "summarize_digest");
             ("total_items", `Int plan.total_items);
             ("chunk_count", `Int (List.length plan.chunks));
             ("max_concurrency", `Int plan.max_concurrency);
             ("succeeded", `Int ok_count);
             ("failed", `Int err_count);
           ])

let execute_memory_recall ~graph ~root_id ~max_hops ~valid_at ~observed_at
    ~include_contradictions =
  let slice =
    Temporal_graph.bfs_neighborhood
      graph
      ~root_id
      ~max_hops
      ~valid_at
      ~observed_at
  in
  let contradictions_json =
    if not include_contradictions then `List []
    else
      let all =
        Temporal_graph.detect_contradictions graph ~valid_at ~observed_at
      in
      `List (List.map Temporal_graph.contradiction_to_yojson all)
  in
  `Assoc
    [
      ("slice", Temporal_graph.subgraph_slice_to_yojson slice);
      ("contradictions", contradictions_json);
    ]

let tool_descriptor_to_yojson (d : tool_descriptor) : Yojson.Safe.t =
  let kind =
    match d.spec with
    | Anything_as_tool _ -> "anything_as_tool"
    | Keeper_as_tool _ -> "keeper_as_tool"
    | Async_as_tool _ -> "async_as_tool"
    | Batch_as_tool _ -> "batch_as_tool"
    | Memory_as_tool _ -> "memory_as_tool"
  in
  `Assoc
    [
      ("tool_name", `String d.tool_name);
      ("summary_one_line", `String d.summary_one_line);
      ("lazy_schema", `Bool d.lazy_schema);
      ("morphism_kind", `String kind);
      ("json_schema", Lazy.force d.json_schema);
    ]

let async_state_to_yojson = function
  | Async_pending { queued_at_ms } ->
      `Assoc
        [
          ("status", `String "pending");
          ("queued_at_ms", `Intlit (Int64.to_string queued_at_ms));
        ]
  | Async_running { started_at_ms; progress_bps } ->
      `Assoc
        [
          ("status", `String "running");
          ("started_at_ms", `Intlit (Int64.to_string started_at_ms));
          ("progress_bps", `Int progress_bps);
        ]
  | Async_settled { completed_at_ms; digest_json } ->
      `Assoc
        [
          ("status", `String "settled");
          ("completed_at_ms", `Intlit (Int64.to_string completed_at_ms));
          ("digest", digest_json);
        ]
  | Async_cancelled { reason } ->
      `Assoc
        [
          ("status", `String "cancelled");
          ("reason", `String reason);
        ]

let async_handle_to_yojson (h : async_handle) : Yojson.Safe.t =
  `Assoc
    [
      ("handle_id", `String h.handle_id);
      ("owner_keeper_id", `String h.owner_keeper_id);
      ("tool_name", `String h.tool_name);
      ("state", async_state_to_yojson h.state);
    ]
