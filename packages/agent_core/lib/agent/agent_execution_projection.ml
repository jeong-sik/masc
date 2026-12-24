open Result_syntax
module Event = Execution_event
module Journal = Execution_journal
module Durable = Journal.Durable_read
module Sequence_map = Map.Make (Int)

module type ID = sig
  type t

  val to_string : t -> string
  val equal : t -> t -> bool
  val compare : t -> t -> int
  val pp : Format.formatter -> t -> unit
end

module Event_id = Event.Event_id
module Run_id = Event.Run_id
module Node_id = Event.Node_id
module Correlation_id = Event.Correlation_id

type provider_request =
  { node_id : Node_id.t
  ; turn : int
  ; ordinal : int
  ; provenance : Llm_provider.Completion_outcome.request_provenance option
  }

type settled_tool_invocation =
  { invocation : Tool_contract.Invocation.t
  ; tool_name : string
  ; input : Yojson.Safe.t
  ; result : Llm_provider.Types.content_block
  ; attempt_admitted : bool
  ; settlement_seq : int
  }

type unsettled_tool_attempt =
  { tool_name : string
  ; is_root_run : bool
  }

type tool_invocations =
  { settled : settled_tool_invocation list
  ; requested_tool_names : string list
  ; unsettled_attempts : unsettled_tool_attempt list
  }

type output_block_kind =
  | Text_block
  | Thinking_block
  | Reasoning_details_block
  | Redacted_thinking_block
  | Image_block
  | Document_block
  | Audio_block

type node_kind =
  | Agent_run of { agent_name : string }
  | Agent_turn of { ordinal : int }
  | Provider_attempt of
      { ordinal : int
      ; target : Binding_identity.Redacted_snapshot.t
      }
  | Output_block of
      { ordinal : int
      ; block_kind : output_block_kind
      }
  | Tool_invocation of
      { provider_tool_use_id : string option
      ; tool_name : string
      ; schedule : Tool_contract.schedule
      ; completion : Tool_contract.completion
      }
  | Tool_attempt

type node =
  { node_id : Node_id.t
  ; run_id : Run_id.t
  ; parent_node_id : Node_id.t option
  ; kind : node_kind
  }

type node_update =
  | Turn_ready of string list
  | Checkpoint_snapshot of Checkpoint_snapshot.t
  | Provider_event of Yojson.Safe.t
  | Provider_request_snapshot of Llm_provider.Completion_outcome.request_provenance
  | Provider_response_snapshot of Llm_provider.Types.api_response
  | Output_delta of Yojson.Safe.t
  | Output_snapshot of Llm_provider.Types.content_block
  | Tool_input_delta of Yojson.Safe.t
  | Tool_input_snapshot of Llm_provider.Types.content_block
  | Tool_progress of Yojson.Safe.t
  | Tool_result of Llm_provider.Types.content_block

type failure_kind =
  | Provider_failure
  | Tool_failure
  | Hook_failure
  | Observer_failure
  | Persistence_failure
  | Protocol_failure
  | Internal_failure

type failure =
  { kind : failure_kind
  ; detail : string
  ; data : Yojson.Safe.t option
  }

type terminal =
  | Succeeded
  | Failed of failure
  | Cancelled of
      { reason : string option
      ; data : Yojson.Safe.t option
      }

type payload =
  | Node_opened of node
  | Node_updated of
      { node_id : Node_id.t
      ; update : node_update
      }
  | Node_closed of
      { node_id : Node_id.t
      ; terminal : terminal
      }

module External_source = Event.External_source

type cause =
  | Internal_event of Event_id.t
  | External_event of
      { source : External_source.t
      ; event_id : string
      }

type event =
  { event_id : Event_id.t
  ; run_id : Run_id.t
  ; correlation_id : Correlation_id.t
  ; seq : int
  ; parent_event_id : Event_id.t option
  ; causes : cause list
  ; payload : payload
  ; event_time : float
  ; observed_at : float
  ; source_clock : Event_envelope.source_clock
  }

type cursor =
  { scope_id : Durable.Scope_id.t
  ; seq : int
  }

type cursor_field =
  | Version
  | Scope_id
  | Sequence

type cursor_decode_error =
  | Cursor_not_object
  | Missing_cursor_field of cursor_field
  | Unexpected_cursor_field of string
  | Duplicate_cursor_field of cursor_field
  | Invalid_cursor_field of
      { field : cursor_field
      ; detail : string
      }
  | Unsupported_cursor_version of
      { expected : int
      ; actual : int
      }

type unexpected_store_error = Durable.unexpected_store_error =
  | Writer_already_active
  | Store_already_attached
  | Store_released
  | Store_release_forbidden
  | Resource_cleanup_failed
  | Construction_cleanup_failed
  | Store_already_exists
  | Correlation_mismatch
  | Sequence_conflict
  | Committed_content_conflict
  | Cursor_scope_mismatch
  | Cursor_ahead
  | Store_poisoned
  | Commit_outcome_unknown

type storage_failure = Durable.storage_failure =
  | Invalid_store_argument of string
  | Store_identity_failure of string
  | Store_io_failure of
      { operation : string
      ; detail : string
      }
  | Store_codec_failure of string
  | Store_not_found
  | Store_initialization_incomplete
  | Store_initialization_conflict
  | Unsupported_store_version of
      { expected : int
      ; actual : int
      }
  | Corrupt_store of
      { offset : int64
      ; detail : string
      }
  | Commit_authority_identity_changed
  | Commit_authority_regressed of
      { previous_committed_offset : int64
      ; actual_committed_offset : int64
      ; previous_last_seq : int
      ; actual_last_seq : int
      }
  | Unexpected_store_failure of
      { kind : unexpected_store_error
      ; detail : string
      }

type cursor_role =
  | After
  | Through

type error =
  | Invalid_limit of int
  | Cursor_scope_mismatch
  | Cursor_ahead of
      { cursor_role : cursor_role
      ; cursor_seq : int
      ; high_watermark : int
      }
  | Locator_not_found of Run_id.t
  | Locator_not_top_level of Run_id.t
  | Semantic_failure of
      { seq : int
      ; detail : string
      }
  | Storage_failure of storage_failure

type page =
  { events : event list
  ; next_cursor : cursor
  ; high_watermark : cursor
  ; has_more : bool
  }

type validated_snapshot =
  { durable : Durable.snapshot
  ; reducer : Journal.Reducer.t
  ; events : Event.t Sequence_map.t
  }

type refresh_outcome = (validated_snapshot, error) result option

type in_flight_refresh =
  { promise : refresh_outcome Eio.Promise.t
  ; resolver : refresh_outcome Eio.Promise.u
  }

(** [mu] protects only snapshot reads, single-flight ownership, and
    publication; file I/O, decoding, and reduction run against an immutable
    base outside the lock. The durable snapshot's typed scope/correlation
    identity is the directory identity key; a path string is never treated as
    identity. Reducer and event maps are persistent immutable values shared
    between successive authority snapshots. *)
type t =
  { codec : Execution_codec_executor.t
  ; dir : Eio.Fs.dir_ty Eio.Path.t
  ; locator_run_id : Run_id.t
  ; scope_id : Durable.Scope_id.t
  ; mu : Eio.Mutex.t
  ; mutable snapshot : validated_snapshot
  ; mutable in_flight_refresh : in_flight_refresh option
  }

let cursor_version = 1

let cursor_to_yojson (cursor : cursor) =
  `Assoc
    [ "version", `Int cursor_version
    ; "scope_id", `String (Durable.Scope_id.to_string cursor.scope_id)
    ; "sequence", `Int cursor.seq
    ]
;;

let cursor_fields = [ "version", Version; "scope_id", Scope_id; "sequence", Sequence ]
let cursor_field_of_name name = List.assoc_opt name cursor_fields

let cursor_field_name = function
  | Version -> "version"
  | Scope_id -> "scope_id"
  | Sequence -> "sequence"
;;

let cursor_decode_error_to_string = function
  | Cursor_not_object -> "execution projection cursor must be an object"
  | Missing_cursor_field field ->
    "execution projection cursor is missing field " ^ cursor_field_name field
  | Unexpected_cursor_field field ->
    "execution projection cursor has unexpected field " ^ field
  | Duplicate_cursor_field field ->
    "execution projection cursor repeats field " ^ cursor_field_name field
  | Invalid_cursor_field { field; detail } ->
    Printf.sprintf
      "execution projection cursor field %s is invalid: %s"
      (cursor_field_name field)
      detail
  | Unsupported_cursor_version { expected; actual } ->
    Printf.sprintf
      "execution projection cursor version %d is unsupported; expected version %d"
      actual
      expected
;;

let cursor_of_yojson json =
  let* fields =
    match json with
    | `Assoc fields -> Ok fields
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error Cursor_not_object
  in
  let rec collect version scope_id sequence = function
    | [] -> Ok (version, scope_id, sequence)
    | (name, value) :: rest ->
      (match cursor_field_of_name name with
       | None -> Error (Unexpected_cursor_field name)
       | Some Version ->
         (match version with
          | Some _ -> Error (Duplicate_cursor_field Version)
          | None -> collect (Some value) scope_id sequence rest)
       | Some Scope_id ->
         (match scope_id with
          | Some _ -> Error (Duplicate_cursor_field Scope_id)
          | None -> collect version (Some value) sequence rest)
       | Some Sequence ->
         (match sequence with
          | Some _ -> Error (Duplicate_cursor_field Sequence)
          | None -> collect version scope_id (Some value) rest))
  in
  let* version, scope_id, sequence = collect None None None fields in
  let* version =
    match version with
    | None -> Error (Missing_cursor_field Version)
    | Some (`Int value) -> Ok value
    | Some _ ->
      Error (Invalid_cursor_field { field = Version; detail = "expected integer" })
  in
  let* () =
    if version = cursor_version
    then Ok ()
    else
      Error (Unsupported_cursor_version { expected = cursor_version; actual = version })
  in
  let* scope_id =
    match scope_id with
    | None -> Error (Missing_cursor_field Scope_id)
    | Some (`String value) ->
      Durable.Scope_id.of_string value
      |> Result.map_error (fun detail ->
        Invalid_cursor_field { field = Scope_id; detail })
    | Some _ ->
      Error (Invalid_cursor_field { field = Scope_id; detail = "expected string" })
  in
  let* seq =
    match sequence with
    | None -> Error (Missing_cursor_field Sequence)
    | Some (`Int value) when value >= 0 -> Ok value
    | Some (`Int _) ->
      Error
        (Invalid_cursor_field
           { field = Sequence; detail = "expected non-negative integer" })
    | Some _ ->
      Error (Invalid_cursor_field { field = Sequence; detail = "expected integer" })
  in
  Ok { scope_id; seq }
;;

let cursor_seq (cursor : cursor) = cursor.seq

let output_block_kind = function
  | Event.Text_block -> Text_block
  | Event.Thinking_block -> Thinking_block
  | Event.Reasoning_details_block -> Reasoning_details_block
  | Event.Redacted_thinking_block -> Redacted_thinking_block
  | Event.Image_block -> Image_block
  | Event.Document_block -> Document_block
  | Event.Audio_block -> Audio_block
;;

let node_kind = function
  | Event.Agent_run { agent_name } -> Agent_run { agent_name }
  | Event.Agent_turn { ordinal } -> Agent_turn { ordinal }
  | Event.Provider_attempt { ordinal; target } -> Provider_attempt { ordinal; target }
  | Event.Output_block { ordinal; block_kind = kind } ->
    Output_block { ordinal; block_kind = output_block_kind kind }
  | Event.Tool_invocation { provider_tool_use_id; tool_name; schedule; completion } ->
    Tool_invocation { provider_tool_use_id; tool_name; schedule; completion }
  | Event.Tool_attempt -> Tool_attempt
;;

let node value =
  { node_id = Event.node_id value
  ; run_id = Event.node_run_id value
  ; parent_node_id = Event.parent_node_id value
  ; kind = node_kind (Event.node_kind value)
  }
;;

let node_update = function
  | Event.Turn_ready names -> Turn_ready names
  | Event.Checkpoint_snapshot value -> Checkpoint_snapshot value
  | Event.Provider_event value -> Provider_event value
  | Event.Provider_request_snapshot value -> Provider_request_snapshot value
  | Event.Provider_response_snapshot value -> Provider_response_snapshot value.Execution_provider_response_snapshot.response
  | Event.Output_delta value -> Output_delta value
  | Event.Output_snapshot value -> Output_snapshot value
  | Event.Tool_input_delta value -> Tool_input_delta value
  | Event.Tool_input_snapshot value -> Tool_input_snapshot value
  | Event.Tool_progress value -> Tool_progress value
  | Event.Tool_result value -> Tool_result value
;;

let failure_kind = function
  | Event.Provider_failure -> Provider_failure
  | Event.Tool_failure -> Tool_failure
  | Event.Hook_failure -> Hook_failure
  | Event.Observer_failure -> Observer_failure
  | Event.Persistence_failure -> Persistence_failure
  | Event.Protocol_failure -> Protocol_failure
  | Event.Internal_failure -> Internal_failure
;;

let failure (value : Event.failure) =
  { kind = failure_kind value.kind; detail = value.detail; data = value.data }
;;

let terminal = function
  | Event.Succeeded -> Succeeded
  | Event.Failed value -> Failed (failure value)
  | Event.Cancelled { reason; data } -> Cancelled { reason; data }
;;

let payload = function
  | Event.Node_opened value -> Node_opened (node value)
  | Event.Node_updated { node_id; update } ->
    Node_updated { node_id; update = node_update update }
  | Event.Node_closed { node_id; terminal = value } ->
    Node_closed { node_id; terminal = terminal value }
;;

let cause = function
  | Event.Internal_event event_id -> Internal_event event_id
  | Event.External_event { source; event_id } -> External_event { source; event_id }
;;

let event value =
  let envelope = Event.envelope value in
  { event_id = Event.event_id value
  ; run_id = Event.run_id value
  ; correlation_id = Event.correlation_id value
  ; seq = Event.seq value
  ; parent_event_id = Event.parent_event_id value
  ; causes = List.map cause (Event.causes value)
  ; payload = payload (Event.payload value)
  ; event_time = envelope.Event_envelope.event_time
  ; observed_at = envelope.observed_at
  ; source_clock = envelope.source_clock
  }
;;

let storage_failure_to_string = function
  | Invalid_store_argument detail -> "invalid store argument: " ^ detail
  | Store_identity_failure detail -> "store identity failure: " ^ detail
  | Store_io_failure { operation; detail } -> operation ^ " failed: " ^ detail
  | Store_codec_failure detail -> "store codec failed: " ^ detail
  | Store_not_found -> "execution store does not exist"
  | Store_initialization_incomplete -> "execution store initialization is incomplete"
  | Store_initialization_conflict -> "execution store initialization conflicts"
  | Unsupported_store_version { expected; actual } ->
    Printf.sprintf "store version %d is unsupported; expected %d" actual expected
  | Corrupt_store { offset; detail } ->
    Printf.sprintf "execution store is corrupt at byte %Ld: %s" offset detail
  | Commit_authority_identity_changed -> "commit authority identity changed"
  | Commit_authority_regressed
      { previous_committed_offset
      ; actual_committed_offset
      ; previous_last_seq
      ; actual_last_seq
      } ->
    Printf.sprintf
      "commit authority regressed from offset %Ld sequence %d to offset %Ld sequence %d"
      previous_committed_offset
      previous_last_seq
      actual_committed_offset
      actual_last_seq
  | Unexpected_store_failure { kind = _; detail } ->
    "unexpected read-only execution store failure: " ^ detail
;;

let error_to_string = function
  | Invalid_limit limit ->
    Printf.sprintf "execution projection page limit must be positive, received %d" limit
  | Cursor_scope_mismatch -> "execution projection cursor belongs to another scope"
  | Cursor_ahead { cursor_role; cursor_seq; high_watermark } ->
    let role =
      match cursor_role with
      | After -> "after"
      | Through -> "through"
    in
    Printf.sprintf
      "execution projection %s cursor %d is ahead of high watermark %d"
      role
      cursor_seq
      high_watermark
  | Locator_not_found run_id ->
    "execution projection locator run was not found: " ^ Run_id.to_string run_id
  | Locator_not_top_level run_id ->
    "execution projection locator does not identify a top-level run: "
    ^ Run_id.to_string run_id
  | Semantic_failure { seq; detail } ->
    Printf.sprintf "execution projection topology failed at sequence %d: %s" seq detail
  | Storage_failure failure -> storage_failure_to_string failure
;;

let validate_snapshot ~locator_run_id ?previous (durable : Durable.snapshot) =
  let reducer, events =
    match previous with
    | None -> Journal.Reducer.empty, Sequence_map.empty
    | Some previous -> previous.reducer, previous.events
  in
  let rec reduce reducer events = function
    | [] -> Ok (reducer, events)
    | value :: rest ->
      Eio.Fiber.yield ();
      (match Journal.Reducer.apply reducer value with
       | Ok reducer ->
         let seq = Event.seq value in
         reduce reducer (Sequence_map.add seq value events) rest
       | Error violation ->
         Error
           (Semantic_failure
              { seq = Event.seq value
              ; detail = Journal.show_invariant_violation violation
              }))
  in
  let* reducer, events = reduce reducer events (Durable.appended_events durable) in
  let* () =
    match Journal.Reducer.find_run reducer locator_run_id with
    | None -> Error (Locator_not_found locator_run_id)
    | Some view ->
      (match view.Journal.parent_attempt with
       | None -> Ok ()
       | Some _ -> Error (Locator_not_top_level locator_run_id))
  in
  if Journal.Reducer.last_seq reducer = Durable.last_seq durable
  then Ok { durable; reducer; events }
  else
    Error
      (Semantic_failure
         { seq = Durable.last_seq durable
         ; detail = "committed sequence does not equal the projected event count"
         })
;;

let load_snapshot ~codec ~dir ~locator_run_id ?previous () =
  let previous_durable = Option.map (fun value -> value.durable) previous in
  let* durable =
    Durable.read_snapshot ~codec ~dir ?previous:previous_durable ()
    |> Result.map_error (fun failure -> Storage_failure failure)
  in
  match previous with
  | Some previous when Durable.same_snapshot previous.durable durable -> Ok previous
  | None -> validate_snapshot ~locator_run_id durable
  | Some previous -> validate_snapshot ~locator_run_id ~previous durable
;;

let open_durable ~codec ~dir ~locator_run_id () =
  let* snapshot = load_snapshot ~codec ~dir ~locator_run_id () in
  Ok
    { codec
    ; dir
    ; locator_run_id
    ; scope_id = Durable.scope_id snapshot.durable
    ; mu = Eio.Mutex.create ()
    ; snapshot
    ; in_flight_refresh = None
    }
;;

let with_lock t f = Eio.Mutex.use_rw ~protect:true t.mu f
let cached_snapshot t = with_lock t (fun () -> t.snapshot)

let claim_refresh t =
  with_lock t (fun () ->
    match t.in_flight_refresh with
    | Some refresh -> `Follow refresh.promise
    | None ->
      let promise, resolver = Eio.Promise.create () in
      let refresh = { promise; resolver } in
      t.in_flight_refresh <- Some refresh;
      `Lead (t.snapshot, refresh))
;;

let settle_refresh t refresh outcome =
  Eio.Cancel.protect (fun () ->
    with_lock t (fun () ->
      t.in_flight_refresh <- None;
      Eio.Promise.resolve refresh.resolver outcome))
;;

let publish_snapshot t ~base candidate =
  with_lock t (fun () ->
    let current = t.snapshot in
    if current == base
    then (
      t.snapshot <- candidate;
      Ok candidate)
    else (
      let current_offset = Durable.committed_offset current.durable in
      let candidate_offset = Durable.committed_offset candidate.durable in
      let current_seq = Durable.last_seq current.durable in
      let candidate_seq = Durable.last_seq candidate.durable in
      let offset_order = Int64.compare candidate_offset current_offset in
      if offset_order <= 0 && candidate_seq <= current_seq
      then Ok current
      else if offset_order >= 0 && candidate_seq >= current_seq
      then (
        t.snapshot <- candidate;
        Ok candidate)
      else (
        let failure =
          Corrupt_store
            { offset = Int64.max current_offset candidate_offset
            ; detail =
                "concurrent commit authorities disagree on offset and sequence order"
            }
        in
        Error (Storage_failure failure))))
;;

let load_and_publish t base =
  let* candidate =
    load_snapshot
      ~codec:t.codec
      ~dir:t.dir
      ~locator_run_id:t.locator_run_id
      ~previous:base
      ()
  in
  publish_snapshot t ~base candidate
;;

let rec refresh t =
  match claim_refresh t with
  | `Follow promise ->
    (match Eio.Promise.await promise with
     | Some outcome -> outcome
     | None -> refresh t)
  | `Lead (base, in_flight) ->
    (match load_and_publish t base with
     | outcome ->
       settle_refresh t in_flight (Some outcome);
       Eio.Fiber.check ();
       outcome
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       settle_refresh t in_flight None;
       Printexc.raise_with_backtrace exn backtrace)
;;

let beginning_cursor t = { scope_id = t.scope_id; seq = 0 }

let current_cursor t =
  let+ snapshot = refresh t in
  { scope_id = t.scope_id; seq = Durable.last_seq snapshot.durable }
;;

let provider_requests t ?(after : cursor option) () =
  let* snapshot = refresh t in
  let* after_seq = match after with
    | None -> Ok 0
    | Some cursor when not (Durable.Scope_id.equal cursor.scope_id t.scope_id) -> Error Cursor_scope_mismatch
    | Some cursor when cursor.seq > Durable.last_seq snapshot.durable ->
      Error (Cursor_ahead {cursor_role=After;cursor_seq=cursor.seq;high_watermark=Durable.last_seq snapshot.durable})
    | Some cursor -> Ok cursor.seq in
  let invalid detail = Error (Semantic_failure {seq=Durable.last_seq snapshot.durable; detail}) in
  let* root = match Journal.Reducer.find_run snapshot.reducer t.locator_run_id with
    | None -> Error (Locator_not_found t.locator_run_id)
    | Some view -> Ok (Journal.run_root view.run) in
  let rec visit records = function
    | [] -> Ok (List.map snd (List.sort (fun (a,_) (b,_) -> Int.compare a b) records))
    | (id, turn)::rest ->
      let* view = match Journal.Reducer.find_node snapshot.reducer id with
        | None -> invalid "provider request descendant disappeared"
        | Some view -> Ok view in
      if not (Event.Run_id.equal (Event.node_run_id view.node) t.locator_run_id)
      then visit records rest
      else
        let children turn = List.map (fun (child:Event.node Journal.event_record) ->
          Event.node_id child.value, turn) view.children @ rest in
        match Event.node_kind view.node with
        | Event.Agent_run _ -> visit records (children turn)
        | Event.Agent_turn {ordinal} -> visit records (children (Some ordinal))
        | Event.Provider_attempt {ordinal;_} ->
          let* turn = match turn with Some turn -> Ok turn
            | None -> invalid "provider request has no owning turn" in
          (match view.materialized with
           | Journal.Provider_attempt_state {request_provenance;_} ->
             let changed = Event.seq view.opened.event > after_seq ||
               List.exists (fun (update:Event.node_update Journal.event_record) ->
                 match update.value with
                 | Event.Provider_request_snapshot _ -> Event.seq update.event > after_seq
                 | Event.Turn_ready _
                 | Event.Checkpoint_snapshot _ | Event.Provider_event _ | Event.Provider_response_snapshot _
                 | Event.Output_delta _ | Event.Output_snapshot _ | Event.Tool_input_delta _
                 | Event.Tool_input_snapshot _ | Event.Tool_progress _ | Event.Tool_result _ -> false)
                 view.updates in
             if changed then visit ((Event.seq view.opened.event, {node_id=id;turn;ordinal;provenance=request_provenance})::records) rest
             else visit records rest
           | Journal.Agent_run_state | Journal.Agent_turn_state | Journal.Output_block_state _
           | Journal.Tool_invocation_state _ | Journal.Tool_attempt_state ->
             invalid "provider request node changed kind")
        | Event.Output_block _ | Event.Tool_invocation _ | Event.Tool_attempt -> visit records rest
  in
  visit [] [root,None]
;;

type checkpoint_observation =
  {snapshot:Checkpoint_snapshot.t;event_id:Event_id.t;run_id:Run_id.t;through:cursor}

let latest_checkpoint t =
  let* snapshot=refresh t in
  let* root=match Journal.Reducer.find_run snapshot.reducer t.locator_run_id with
    | None -> Error (Locator_not_found t.locator_run_id)
    | Some run -> Ok (Journal.run_root run.run) in
  let* view=match Journal.Reducer.find_node snapshot.reducer root with
    | None -> Error (Semantic_failure {seq=Durable.last_seq snapshot.durable;
                  detail="checkpoint root disappeared"})
    | Some view -> Ok view in
  Ok (List.fold_left (fun latest (record:Event.node_update Journal.event_record) ->
    match record.value with
    | Event.Checkpoint_snapshot snapshot -> Some
      {snapshot;event_id=Event.event_id record.event;run_id=Event.run_id record.event;
       through={scope_id=t.scope_id;seq=Event.seq record.event}}
    | Event.Turn_ready _
    | Event.Provider_event _ | Event.Provider_request_snapshot _ | Event.Provider_response_snapshot _
    | Event.Output_delta _ | Event.Output_snapshot _ | Event.Tool_input_delta _
    | Event.Tool_input_snapshot _ | Event.Tool_progress _ | Event.Tool_result _ -> latest)
    None view.updates)
;;

let tool_invocations t =
  let* snapshot = refresh t in
  let invalid detail =
    Error (Semantic_failure { seq = Durable.last_seq snapshot.durable; detail })
  in
  let read id =
    match Journal.Reducer.find_node snapshot.reducer id with
    | Some view -> Ok view
    | None -> invalid "settled invocation descendant disappeared"
  in
  let* root = match Journal.Reducer.find_run snapshot.reducer t.locator_run_id with
    | None -> Error (Locator_not_found t.locator_run_id)
    | Some view -> Ok (Journal.run_root view.run)
  in
  let settlement_sequence (view : Journal.node_view) =
    let sequences = List.filter_map
        (fun (update : Event.node_update Journal.event_record) ->
           match update.value with
           | Event.Tool_result _ -> Some (Event.seq update.event)
           | Event.Turn_ready _
           | Event.Checkpoint_snapshot _ | Event.Provider_request_snapshot _ | Event.Provider_event _ | Event.Provider_response_snapshot _
           | Event.Output_delta _ | Event.Output_snapshot _
           | Event.Tool_input_delta _ | Event.Tool_input_snapshot _
           | Event.Tool_progress _ -> None)
        view.updates in
    match sequences with
    | [sequence] -> Ok sequence
    | [] | _ :: _ :: _ -> invalid "settled invocation has no unique result event"
  in
  (* The tool uses one recorded provider response asked for. *)
  let requested_by (view : Journal.node_view) =
    match view.materialized with
    | Journal.Provider_attempt_state {response=None; _} -> Ok []
    | Journal.Provider_attempt_state {response=Some {Execution_provider_response_snapshot.response; admission=_}; _} ->
      Ok (List.filter_map (function
        | Llm_provider.Types.ToolUse use -> Some use.name
        | Llm_provider.Types.Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _
        | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _ -> None) response.content)
    | Journal.Agent_run_state | Journal.Agent_turn_state | Journal.Output_block_state _
    | Journal.Tool_invocation_state _ | Journal.Tool_attempt_state ->
      invalid "provider attempt holds another node's state"
  in
  let rec visit_unsettled acc = function
    | [] -> Ok (List.rev acc)
    | id :: rest ->
      Eio.Fiber.yield ();
      let* view = read id in
      let* acc =
        match view.materialized with
        | Journal.Tool_invocation_state { result = None; _ } ->
          (match view.children with
           | [] -> Ok acc
           | _ :: _ ->
             (match Event.node_kind view.node with
              | Event.Tool_invocation { tool_name; _ } ->
                Ok
                  ({ tool_name
                   ; is_root_run =
                       Event.Run_id.equal (Event.node_run_id view.node) t.locator_run_id
                   }
                   :: acc)
              | Event.Agent_run _ | Event.Agent_turn _ | Event.Provider_attempt _
              | Event.Output_block _ | Event.Tool_attempt ->
                invalid "tool invocation state held by non-invocation node"))
        | Journal.Tool_invocation_state { result = Some _; _ }
        | Journal.Agent_run_state | Journal.Agent_turn_state
        | Journal.Provider_attempt_state _ | Journal.Output_block_state _
        | Journal.Tool_attempt_state -> Ok acc
      in
      visit_unsettled acc
        (List.rev_append
           (List.rev_map
              (fun (child : Event.node Journal.event_record) -> Event.node_id child.value)
              view.children)
           rest)
  in
  let* unsettled_attempts = visit_unsettled [] [ root ] in
  let rec visit records requested = function
    | [] ->
      Ok { settled = List.sort (fun a b -> Int.compare a.settlement_seq b.settlement_seq) records
         ; requested_tool_names = List.rev requested
         ; unsettled_attempts }
    | (id, turn) :: rest ->
      Eio.Fiber.yield ();
      let* view = read id in
      if not (Event.Run_id.equal (Event.node_run_id view.node) t.locator_run_id)
      then visit records requested rest
      else
        let children turn =
          List.map (fun (child : Event.node Journal.event_record) ->
            Event.node_id child.value, turn) view.children @ rest
        in
        match Event.node_kind view.node with
        | Event.Agent_turn {ordinal} -> visit records requested (children (Some ordinal))
        | Event.Agent_run _ -> visit records requested (children turn)
        | Event.Provider_attempt _ ->
          let* asked = requested_by view in
          visit records (List.rev_append asked requested) (children turn)
        | Event.Output_block _ | Event.Tool_attempt -> visit records requested rest
        | Event.Tool_invocation {tool_name; schedule; completion; _} ->
          match view.materialized with
          | Journal.Tool_invocation_state {result=None; _} -> visit records requested rest
          | Journal.Tool_invocation_state {input=Some (Llm_provider.Types.ToolUse use);
                                          result=Some (Llm_provider.Types.ToolResult result as block)} ->
            let* turn = match turn with
              | Some turn -> Ok turn
              | None -> invalid "settled invocation has no owning turn" in
            let* () = if String.equal use.name tool_name && String.equal use.id result.tool_use_id
              then Ok () else invalid "settled invocation input and result identities differ" in
            let* settlement_seq = settlement_sequence view in
            let attempt_admitted = List.exists
                (fun (child : Event.node Journal.event_record) ->
                   match Event.node_kind child.value with
                   | Event.Tool_attempt -> true
                   | Event.Agent_run _ | Event.Agent_turn _ | Event.Provider_attempt _
                   | Event.Output_block _ | Event.Tool_invocation _ -> false)
                view.children in
            let* occurrence=Tool_contract.Occurrence.of_strings
                ~run_id:(Event.Run_id.to_string (Event.node_run_id view.node))
                ~node_id:(Event.Node_id.to_string (Event.node_id view.node))
                |> Result.map_error (fun _ -> Semantic_failure
                  {seq=settlement_seq;detail="invalid settled tool occurrence identity"}) in
            let invocation = Tool_contract.Invocation.of_occurrence occurrence
                ~tool_use_id:use.id ~turn ~schedule ~completion in
            visit ({invocation; tool_name; input=use.input; result=block;
                    attempt_admitted; settlement_seq} :: records) requested rest
          | Journal.Tool_invocation_state {input=None; result=Some _}
          | Journal.Tool_invocation_state
              {input=Some (Llm_provider.Types.Text _ | Thinking _ | ReasoningDetails _
                          | RedactedThinking _ | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _);
               result=Some _}
          | Journal.Tool_invocation_state
              {input=Some (Llm_provider.Types.ToolUse _);
               result=Some (Llm_provider.Types.Text _ | Thinking _ | ReasoningDetails _
                           | RedactedThinking _ | ToolUse _ | ToolReference _ | Image _ | Document _ | Audio _)}
          | Journal.Agent_run_state | Journal.Agent_turn_state
          | Journal.Provider_attempt_state _ | Journal.Output_block_state _
          | Journal.Tool_attempt_state ->
            invalid "settled invocation has invalid canonical input or result"
  in
  visit [] [] [root, None]
;;

let settled_tool_invocations t =
  Result.map (fun invocations -> invocations.settled) (tool_invocations t)
;;

let tree_recovery_evidence snapshot run ~missing =
  Execution_agent_scope.recovery_evidence_from_tree
    ~root:(Journal.run_root run)
    ~read_node:(fun node ->
      Eio.Fiber.yield ();
      match Journal.Reducer.find_node snapshot.reducer node with
      | Some view -> Ok view
      | None -> Error (Semantic_failure
          {seq=Durable.last_seq snapshot.durable; detail=missing}))
;;

let terminal_recovery_from_snapshot t snapshot =
  match Journal.Reducer.find_run snapshot.reducer t.locator_run_id with
  | None -> Error (Locator_not_found t.locator_run_id)
  | Some {Journal.status=Running; _} -> Ok None
  | Some {Journal.status=Finished terminal; run; _} ->
    let+ recovery = tree_recovery_evidence snapshot run
      ~missing:"terminal execution descendant disappeared" in
    Some (terminal.value, recovery)
;;

let terminal_recovery t =
  let* snapshot = refresh t in
  terminal_recovery_from_snapshot t snapshot
;;

type ownership_observation =
  | Owner_awaiting
  | Owner_lost of Execution_agent_scope.recovery_evidence
  | Terminal_observed of Event.terminal * Execution_agent_scope.recovery_evidence

let observe_ownership t =
  let* terminal = terminal_recovery t in
  match terminal with
  | Some (terminal, evidence) -> Ok (Terminal_observed (terminal, evidence))
  | None ->
    let* observation =
      Execution_event_store.with_writer_absent ~dir:t.dir (fun () ->
        (* Joining a refresh begun before the lock could return a pre-terminal
           snapshot after its writer has committed and released authority. *)
        let* snapshot = load_and_publish t (cached_snapshot t) in
        match Journal.Reducer.find_run snapshot.reducer t.locator_run_id with
        | None -> Error (Locator_not_found t.locator_run_id)
        | Some {Journal.status=Finished terminal; run; _} ->
          let+ evidence = tree_recovery_evidence snapshot run
            ~missing:"terminal execution descendant disappeared" in
          Terminal_observed (terminal.value, evidence)
        | Some {Journal.status=Running; run; _} ->
          (* No writer holds this scope and none is admitted during the read,
             so the tree is what the lost writer last committed. *)
          let+ evidence = tree_recovery_evidence snapshot run
            ~missing:"lost execution descendant disappeared" in
          Owner_lost evidence)
      |> Result.map_error (fun error -> Storage_failure (Durable.storage_failure error))
    in
    match observation with
    | Execution_event_store.Writer_active -> Ok Owner_awaiting
    | Writer_absent observed -> observed
;;

let cursor_matches scope_id (cursor : cursor) =
  Durable.Scope_id.equal scope_id cursor.scope_id
;;

let events_slice events ~first_seq ~count =
  let rec collect seq remaining acc =
    if remaining = 0
    then Ok (List.rev acc)
    else (
      Eio.Fiber.yield ();
      match Sequence_map.find_opt seq events with
      | Some event -> collect (seq + 1) (remaining - 1) (event :: acc)
      | None ->
        Error
          (Semantic_failure { seq; detail = "committed projection sequence is missing" }))
  in
  collect first_seq count []
;;

type source_page =
  { source_events:Event.t list
  ; source_next:cursor
  ; source_high:cursor
  ; source_more:bool
  ; source_snapshot:validated_snapshot
  }

let read_source_page t ~after ?through ~limit () =
  if limit <= 0
  then Error (Invalid_limit limit)
  else if not (cursor_matches t.scope_id after)
  then Error Cursor_scope_mismatch
  else if
    match through with
    | None -> false
    | Some cursor -> not (cursor_matches t.scope_id cursor)
  then Error Cursor_scope_mismatch
  else
    let* snapshot =
      match through with
      | Some cursor ->
        let cached = cached_snapshot t in
        if cursor.seq <= Durable.last_seq cached.durable then Ok cached else refresh t
      | None -> refresh t
    in
    let high_watermark =
      match through with
      | None -> Durable.last_seq snapshot.durable
      | Some cursor -> cursor.seq
    in
    if high_watermark > Durable.last_seq snapshot.durable
    then
      Error
        (Cursor_ahead
           { cursor_role = Through
           ; cursor_seq = high_watermark
           ; high_watermark = Durable.last_seq snapshot.durable
           })
    else if after.seq > high_watermark
    then
      Error (Cursor_ahead { cursor_role = After; cursor_seq = after.seq; high_watermark })
    else (
      let count = min limit (high_watermark - after.seq) in
      let next_seq = after.seq + count in
      let+ events = events_slice snapshot.events ~first_seq:(after.seq + 1) ~count in
      { source_events=events
      ; source_next={scope_id=t.scope_id;seq=next_seq}
      ; source_high={scope_id=t.scope_id;seq=high_watermark}
      ; source_more=next_seq < high_watermark
      ; source_snapshot=snapshot
      })
;;

let read_page t ~after ?through ~limit () =
  let+ page=read_source_page t ~after ?through ~limit () in
  { events=List.map event page.source_events
  ; next_cursor=page.source_next
  ; high_watermark=page.source_high
  ; has_more=page.source_more
  }

type bus_observation = {run_id:Run_id.t;event:Event_bus.event;through:cursor}
type bus_observation_page =
  {observations:bus_observation list;next_cursor:cursor;high_watermark:cursor;has_more:bool}
type tool_observation = bus_observation
type tool_observation_page = bus_observation_page

let read_bus_observations t ?run ~after ?through ~limit () =
  let* page=read_source_page t ~after ?through ~limit () in
  let* ()=match run with
    | None -> Ok ()
    | Some run -> match Journal.Reducer.find_run page.source_snapshot.reducer run with
      | Some _ -> Ok () | None -> Error (Locator_not_found run) in
  let rec project acc = function
    | [] -> Ok (List.rev acc)
    | source::rest ->
      if Option.fold ~none:false ~some:(fun run -> not (Event.Run_id.equal run (Event.run_id source))) run
      then project acc rest
      else
        let* observation=Execution_bus_observation.project
            ~find_node:(Journal.Reducer.find_node page.source_snapshot.reducer) source
            |> Result.map_error (fun error -> Semantic_failure
              {seq=Event.seq source;detail=Execution_bus_observation.error_to_string error}) in
        match observation with
        | None -> project acc rest
        | Some event -> project ({run_id=Event.run_id source;event;through={scope_id=t.scope_id;seq=Event.seq source}}::acc) rest in
  let+ observations=project [] page.source_events in
  { observations;next_cursor=page.source_next;high_watermark=page.source_high;has_more=page.source_more }

let read_tool_observations t ?run ~after ?through ~limit () =
  let+ page = read_bus_observations t ?run ~after ?through ~limit () in
  let observations = List.filter (fun (observation:bus_observation) ->
    match observation.event.payload with
    | ToolCalled _ | ToolCompleted _ -> true
    | AgentStarted _ | AgentCompleted _ | AgentYielded _ | AgentInputRequired _ | AgentFailed _ | AgentCancelled _
    | TurnStarted _ | TurnReady _ | TurnCompleted _ | HandoffRequested _ | HandoffCompleted _
    | ElicitationCompleted _ | ToolApprovalCompleted _ | InferenceTelemetry _ | Custom _ -> false)
    page.observations in
  {page with observations}
