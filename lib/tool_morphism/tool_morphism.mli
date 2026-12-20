(** Unified `*-as-a-Tool` Morphism Algebra.

    Reifies five orthogonal agentic capabilities into one uniform, lazy-loadable
    tool descriptor and execution receipt contract so Keepers avoid carrying
    bloated static schemas (`66,271 B` prompt overhead) or passive memory dumps
    (`40,761 B`):
    1. `Anything_as_tool` — external HTTP/CLI/Wiki/Artifact/Browser endpoint
    2. `Keeper_as_tool` — specialist peer Keeper callable as an isolated function
    3. `Async_as_tool` — non-blocking future handle (`Pending | Running | Settled | Cancelled`)
    4. `Batch_as_tool` — deterministic chunked map-reduce over homogeneous items
    5. `Memory_as_tool` — active on-demand bi-temporal graph neighborhood recall *)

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

val synthesize_descriptor :
  tool_name:string ->
  summary_one_line:string ->
  lazy_schema:bool ->
  morphism_spec ->
  (tool_descriptor, string) result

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

val create_async_handle :
  handle_id:string ->
  owner_keeper_id:string ->
  tool_name:string ->
  queued_at_ms:int64 ->
  async_handle

val transition_async_handle :
  async_handle ->
  async_state ->
  (async_handle, string) result

type 'a batch_plan = {
  total_items : int;
  chunk_size : int;
  max_concurrency : int;
  chunks : 'a list list;
}

val plan_batch :
  chunk_size:int ->
  max_concurrency:int ->
  'a list ->
  ('a batch_plan, string) result

val execute_batch_pure :
  reducer:batch_reducer ->
  worker:('a -> (Yojson.Safe.t, string) result) ->
  'a batch_plan ->
  (Yojson.Safe.t, string) result

val execute_memory_recall :
  graph:Temporal_graph.t ->
  root_id:string ->
  max_hops:int ->
  valid_at:int64 ->
  observed_at:int64 ->
  include_contradictions:bool ->
  Yojson.Safe.t

val tool_descriptor_to_yojson : tool_descriptor -> Yojson.Safe.t
val async_handle_to_yojson : async_handle -> Yojson.Safe.t
