(** See [Dashboard_agent_core_bridge.mli]. *)

let broadcast_hook = Atomic.make (fun ~about:(_ : Sse_about.t) (_ : Yojson.Safe.t) -> ())
let set_broadcast_hook f = Atomic.set broadcast_hook f

let per_provider_cap = 200

type status =
  | Success
  | Error of { transient : bool }
  | Cancelled of { reason : string }

type throughput =
  | Native_decode of float
  | Timed_decode of float
  | Request_average of float

type sample = {
  provider_id : string;
  model_id : string;
  ttfb_ms : float option;
  total_duration_ms : float option;
  run_duration_ms : float option;
  serialization_ms : float option;
  usage_reported : bool;
  input_tokens : int option;
  output_tokens : int option;
  throughput : throughput option;
  cost_usd : float option;
  cache_hit : bool option;
  status : status;
  retry_count : int option;
}

(* Guards [table]. Critical sections are short — queue push, fold, or clear.
   Stdlib.Mutex is chosen over Eio.Mutex because record/read may be called
   from different domains, and the section never yields to Eio. Same
   rationale as Dashboard_attribution. *)
let mu = Mutex.create ()

(* Per-provider FIFO. Head = oldest, tail = newest. *)
let table : (string, (sample * float) Queue.t) Hashtbl.t =
  Hashtbl.create 8

let with_lock f = Mutex.protect mu f

let status_to_yojson = function
  | Success -> `Assoc [ ("kind", `String "success") ]
  | Error { transient } ->
      `Assoc
        [
          ("kind", `String "error");
          ("transient", `Bool transient);
        ]
  | Cancelled { reason } ->
      `Assoc
        [
          ("kind", `String "cancelled");
          ("reason", `String reason);
        ]

let measured = function
  | Some n as v when Measured_samples.valid n -> v
  | Some _ | None -> None

let count = function
  | Some n as v when n >= 0 -> v
  | Some _ | None -> None

let native_basis = "native_decode"
let timed_basis = "timed_decode"
let request_basis = "request_average"

let throughput_fields = function
  | None -> `Null, `Null
  | Some value ->
    let rate, basis =
      match value with
      | Native_decode rate -> rate, native_basis
      | Timed_decode rate -> rate, timed_basis
      | Request_average rate -> rate, request_basis
    in
    if Measured_samples.valid rate then `Float rate, `String basis else `Null, `Null

let valid_throughput ~(value : Yojson.Safe.t) ~(basis : Yojson.Safe.t option) =
  let valid_basis () =
    match basis with
    | None -> true
    | Some (`String label) -> List.mem label [native_basis; timed_basis; request_basis]
    | Some _ -> false
  in
  match value with
  | `Null -> basis = None || basis = Some `Null
  | `Float n -> Measured_samples.valid n && valid_basis ()
  | `Int n -> n >= 0 && valid_basis ()
  | `Bool _ | `Intlit _ | `String _ | `List _ | `Assoc _ -> false

let sample_to_yojson (s : sample) =
  let rate, basis = throughput_fields s.throughput in
  let metric n = Json_util.float_opt_to_json (measured n) in
  `Assoc
    [
      ("provider_id", `String s.provider_id);
      ("model_id", `String s.model_id);
      ("ttfb_ms", metric s.ttfb_ms);
      ("total_duration_ms", metric s.total_duration_ms);
      ("run_duration_ms", metric s.run_duration_ms);
      ("serialization_ms", metric s.serialization_ms);
      ("usage_reported", `Bool s.usage_reported);
      ("input_tokens", Json_util.int_opt_to_json (count s.input_tokens));
      ("output_tokens", Json_util.int_opt_to_json (count s.output_tokens));
      ("throughput_tokens_per_s", rate);
      ("throughput_basis", basis);
      ("cost_usd", metric s.cost_usd);
      ("cache_hit", Json_util.bool_opt_to_json s.cache_hit);
      ("status", status_to_yojson s.status);
      ("retry_count", Json_util.int_opt_to_json (count s.retry_count));
    ]

let sample_entry_to_yojson (s, recorded_at) =
  `Assoc
    [
      ("sample", sample_to_yojson s);
      ("recorded_at", `Float recorded_at);
    ]

let broadcast_sample_entry entry =
  let sample, recorded_at = entry in
  let json =
    `Assoc
      [
        ("type", `String "agent_core_telemetry_sample");
        ("payload", sample_entry_to_yojson entry);
        ("provider_id", `String sample.provider_id);
        ("model_id", `String sample.model_id);
        ("ts_unix", `Float recorded_at);
      ]
  in
  (* Agent labels are absent, so this is a workspace observation. *)
  try Atomic.get broadcast_hook ~about:Sse_about.Workspace json
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
      Log.Dashboard.warn "agent_core telemetry SSE broadcast failed: %s"
        (Printexc.to_string exn)

let record_with_time ~now (s : sample) =
  let entry = (s, now) in
  with_lock (fun () ->
      let q =
        match Hashtbl.find_opt table s.provider_id with
        | Some q -> q
        | None ->
            let q = Queue.create () in
            Hashtbl.add table s.provider_id q;
            q
      in
      Queue.push entry q;
      while Queue.length q > per_provider_cap do
        ignore (Queue.pop q)
      done);
  broadcast_sample_entry entry

let record (s : sample) = record_with_time ~now:(Unix.gettimeofday ()) s

let rate ~tokens ~ms =
  match count tokens, measured ms with
  | Some n, Some elapsed when elapsed > 0. ->
    measured (Some (1000. *. float_of_int n /. elapsed))
  | _ -> None

let throughput ~output_tokens ~total_duration_ms timings =
  let request () =
    Option.map (fun x -> Request_average x) (rate ~tokens:output_tokens ~ms:total_duration_ms)
  in
  match timings with
  | None -> request ()
  | Some (t : Agent_core.Types.inference_timings) ->
    match measured t.predicted_per_second with
    | Some x -> Some (Native_decode x)
    | None ->
      match rate ~tokens:t.predicted_n ~ms:t.predicted_ms with
      | Some x -> Some (Timed_decode x)
      | None -> request ()

let sample_of_response ~provider_id ~model_id ?total_duration_ms ?run_duration_ms
    ?serialization_ms ?retry_count ~status (response : Agent_core.Types.api_response) =
  let usage = response.usage in
  let { Llm_provider.Types.reported_input_tokens = input_tokens
      ; reported_output_tokens = output_tokens } =
    Llm_provider.Types.reported_tokens response
  in
  let telemetry = response.telemetry in
  let total_duration_ms =
    match measured total_duration_ms with
    | Some _ as measured_request -> measured_request
    | None ->
      Option.bind telemetry (fun t -> Option.map float_of_int (count t.request_latency_ms))
  in
  {
    provider_id;
    model_id;
    ttfb_ms = Option.bind telemetry (fun t -> measured t.ttfrc_ms);
    total_duration_ms;
    run_duration_ms = measured run_duration_ms;
    serialization_ms = measured serialization_ms;
    usage_reported = Option.is_some usage || Option.is_some input_tokens || Option.is_some output_tokens;
    input_tokens;
    output_tokens;
    throughput =
      throughput ~output_tokens ~total_duration_ms (Option.bind telemetry (fun t -> t.timings));
    cost_usd = Option.bind usage (fun u -> measured u.cost_usd);
    cache_hit = Llm_provider.Types.cache_hit response;
    status;
    retry_count = count retry_count;
  }

let record_response ~provider_id ~model_id ?total_duration_ms ?run_duration_ms ?serialization_ms
    ?retry_count ~status response =
  record
    (sample_of_response ~provider_id ~model_id ?total_duration_ms ?run_duration_ms
       ?serialization_ms ?retry_count ~status response)

let snapshot_provider provider =
  with_lock (fun () ->
      match Hashtbl.find_opt table provider with
      | None -> []
      | Some q -> Queue.fold (fun acc x -> x :: acc) [] q)

let snapshot_all () =
  with_lock (fun () ->
      Hashtbl.fold
        (fun _ q acc -> Queue.fold (fun a x -> x :: a) acc q)
        table [])

let recent ?provider ?(limit = 50) () =
  let xs =
    match provider with
    | Some p -> snapshot_provider p
    | None -> snapshot_all ()
  in
  let sorted =
    List.sort (fun (_, t1) (_, t2) -> Float.compare t2 t1) xs
  in
  List.take limit sorted

type distribution = {
  count : int;
  p50_ms : float;
  p95_ms : float;
  p99_ms : float;
}

type summary = {
  sample_count : int;
  first_chunk : distribution option;
  request : distribution option;
  run : distribution option;
  cache_count : int;
  cache_hit_ratio : float option;
  cost_count : int;
  total_cost_usd : float option;
  error_ratio : float option;
  cancelled_count : int;
}

let distribution values =
  Option.map
    (fun (r : Measured_samples.nearest_ranks) ->
      { count = Measured_samples.length values; p50_ms = r.p50; p95_ms = r.p95; p99_ms = r.p99 })
    (Measured_samples.nearest_ranks_in_place values)

let ratio n total =
  if total = 0 then None else Some (float_of_int n /. float_of_int total)

let summary ?provider ?limit () =
  let entries = recent ?provider ?limit () in
  let first = Measured_samples.create () in
  let requests = Measured_samples.create () in
  let runs = Measured_samples.create () in
  let cache_count = ref 0 and hits = ref 0 in
  let cost_count = ref 0 and cost = ref 0. in
  let samples = ref 0 and errors = ref 0 and cancelled = ref 0 in
  let add values = function None -> () | Some n -> Measured_samples.add values n in
  List.iter (fun ((s : sample), _) ->
    incr samples;
    add first s.ttfb_ms;
    add requests s.total_duration_ms;
    add runs s.run_duration_ms;
    (match s.cache_hit with
     | None -> ()
     | Some hit -> incr cache_count; if hit then incr hits);
    (match measured s.cost_usd with
     | None -> ()
     | Some amount -> incr cost_count; cost := !cost +. amount);
    match s.status with
    | Success -> ()
    | Error _ -> incr errors
    | Cancelled _ -> incr cancelled)
    entries;
  { sample_count = !samples;
    first_chunk = distribution first;
    request = distribution requests;
    run = distribution runs;
    cache_count = !cache_count;
    cache_hit_ratio = ratio !hits !cache_count;
    cost_count = !cost_count;
    total_cost_usd = (if !cost_count = 0 then None else measured (Some !cost));
    error_ratio = ratio !errors !samples;
    cancelled_count = !cancelled;
  }

let clear ?provider () =
  with_lock (fun () ->
      match provider with
      | Some p ->
          Hashtbl.remove table p
      | None ->
          Hashtbl.reset table)
