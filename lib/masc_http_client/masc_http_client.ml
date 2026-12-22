(** Masc_http_client — typed pool front-end for outbound HTTP.

    All callers go through a per-domain [Pool.t] via
    [post_sync] / [get_sync] / [get_response_sync]; each OCaml Domain
    (OS thread) gets its own pool instance stored in [Domain.DLS],
    keyed lazily on first HTTP call.

    Why per-domain: [Eio.Switch] is domain-local.  A global singleton
    pool created on the main domain would cause
    [Invalid_argument "Switch accessed from wrong domain!"] when
    Domain_pool worker fibers try to make HTTP requests through it.
    Per-domain pools eliminate this class of error entirely because
    each pool's Piaf connections share the creating domain's switch.

    Why [Domain.DLS]: zero-cost fast path ([Domain.DLS.get] is a
    domain-local array lookup — no mutex, no blocking).  Pool creation
    happens at most once per domain lifetime.  This avoids the
    [Stdlib.Mutex] blocking problem where locking a mutex blocks
    the entire domain's fiber scheduler.

    Prior art: the original design used a global singleton pool whose
    Eio.Switch belonged to the main domain.  Fibers running on
    Domain_pool worker domains would access this switch →
    [Invalid_argument "Switch accessed from wrong domain!"] →
    [Eio.Mutex.Poisoned] on the pool mutex → permanent 500 on every
    outbound HTTP call until restart.  See PR #20476 for the full
    incident analysis. *)

type response = Pool.response = {
  status : int;
  headers : (string * string) list;
  body : string;
}

let default_request_timeout_sec = 10.0

(* The request's wall-clock window is [Pool.request]'s, armed once there
   with the same [clock] and [timeout_sec]. These entry points used to arm a
   second copy of it around the pool call: it started first, so it always
   fired first, and the pool's own window never decided anything. *)

(* ── Per-domain pool via Domain.DLS ───────────────────────────────── *)

(* [Domain.DLS] provides a mutex-free, per-domain key-value store.
   [Domain.DLS.get] is O(1) — a domain-local array index lookup with
   no synchronization overhead.  This makes the fast path (pool
   already exists) essentially free.

   Pool lifecycle: each pool registers [Eio.Switch.on_release] during
   [Pool.create], so cleanup happens automatically when the domain's
   switch is released.  No explicit teardown needed. *)

let pool_key : Pool.t option Domain.DLS.key =
  Domain.DLS.new_key (fun () -> None)

type failure =
  | Pool_unavailable
  | Request_failed of Pool.request_error

let failure_to_string = function
  | Pool_unavailable ->
    "masc_http_client: Eio_context.set_env not called — \
     the HTTP connection pool cannot be initialized.  This indicates a \
     bootstrap-order bug (Pool.request from before \
     Server_runtime_bootstrap.create_server_state)."
  | Request_failed error -> Pool.request_error_to_string error

type reach =
  | Not_sent
  | Maybe_sent

let reach_of_failure = function
  | Pool_unavailable -> Not_sent
  | Request_failed
      (Pool.Connect_failed _ | Pool.Connect_held_back _ | Pool.Invalid_request _) ->
    Not_sent
  | Request_failed
      ( Pool.Timed_out _ | Pool.Idle_timed_out _ | Pool.Body_limit_exceeded _
      | Pool.Exchange_failed _ ) ->
    Maybe_sent

(* Registry of all created pools, for metrics aggregation.
   Stdlib.Mutex protected because writes (pool creation) and reads
   (metrics snapshots) happen on different domains.  This mutex is
   NOT on the request hot path — it's touched only during pool
   creation (once per domain) and periodic metrics export. *)
let all_pools : (int * Pool.t) list ref = ref []
let all_pools_mu = Stdlib.Mutex.create ()

let register_pool did p =
  Stdlib.Mutex.lock all_pools_mu;
  (try all_pools := (did, p) :: !all_pools with
   | exn -> Stdlib.Mutex.unlock all_pools_mu; raise exn);
  Stdlib.Mutex.unlock all_pools_mu

let unregister_pool p =
  Stdlib.Mutex.lock all_pools_mu;
  Fun.protect ~finally:(fun () -> Stdlib.Mutex.unlock all_pools_mu)
    (fun () -> all_pools := List.filter (fun (_, candidate) -> candidate != p) !all_pools)

let with_scoped_pool ~sw ~env f =
  let previous = Domain.DLS.get pool_key in
  let p = Pool.create ~sw ~env () in
  Domain.DLS.set pool_key (Some p);
  register_pool (Domain.self () :> int) p;
  let closed = ref false in
  let close () =
    if not !closed then (
      closed := true;
      Domain.DLS.set pool_key previous;
      unregister_pool p;
      Pool.shutdown p)
  in
  Eio.Switch.on_release sw close;
  (* on_release alone is too late: Switch.run first joins Piaf's connection
     fibers. Close these while still inside the callback, including failure. *)
  Fun.protect ~finally:(fun () -> Eio.Cancel.protect close) f

(* Every fiber of the domain shares the pool, so on the root switch's own
   domain the pool belongs to that switch, whoever asks first. Owned by a
   Keeper turn's switch, a cancelled turn would raise [Cancelled] in requests
   of fibers nobody cancelled until that switch is released. Another domain
   has no root switch to fork on; its pool goes on the switch bound there. *)
let pool_switch () =
  match Eio_context.get_owner_root_switch_opt () with
  | Some _ as root -> root
  | None -> Eio_context.get_switch_opt ()

let with_pool f =
  match Domain.DLS.get pool_key with
  | Some p -> f p
  | None ->
    (match pool_switch (), Eio_context.get_env_opt () with
     | Some sw, Some env ->
       let p = Pool.create ~sw ~env () in
       Domain.DLS.set pool_key (Some p);
       register_pool (Domain.self () :> int) p;
       Eio.Switch.on_release sw (fun () ->
         (match Domain.DLS.get pool_key with
          | Some current when current == p -> Domain.DLS.set pool_key None
          | _ -> ());
         unregister_pool p);
       f p
     | _ -> Error Pool_unavailable)

(* ── Public API ───────────────────────────────────────────────────── *)

let has_header name headers =
  let target = String.lowercase_ascii name in
  List.exists (fun (k, _) -> String.lowercase_ascii k = target) headers
;;

let ensure_default_headers headers =
  if has_header "user-agent" headers
  then headers
  else ("User-Agent", "masc/" ^ Build_version.current) :: headers
;;

(* The one typed entry point every buffered helper below goes through. The
   helpers turn [failure] into text at this boundary because their callers
   only report it; a caller that says the failure on a screen uses this. *)
let request ?clock ?timeout_sec ?max_body_bytes ?resolved_addresses ?path_encoding
    ~method_ ~url ~headers ?body () =
  let headers = ensure_default_headers headers in
  with_pool @@ fun pool ->
  Pool.request pool ?clock ?timeout_seconds:timeout_sec ?max_body_bytes
    ?resolved_addresses ?path_encoding ~method_ ~url ~headers ?body ()
  |> Result.map_error (fun error -> Request_failed error)

let request_stream ~retention ~clock ~idle_timeout_sec ?header_timeout_seconds
    ~method_ ~url ~headers ?body ?on_response ~on_chunk () =
  let headers = ensure_default_headers headers in
  with_pool @@ fun pool ->
  Pool.request_streaming pool ~retention ~clock ~idle_timeout_sec
    ?header_timeout_seconds ~method_ ~url ~headers ?body ?on_response ~on_chunk
    ()
  |> Result.map_error (fun error -> Request_failed error)

let status_and_body = function
  | Ok { Pool.status; body; _ } -> Ok (status, body)
  | Error failure -> Error (failure_to_string failure)

let post_sync ?clock ?timeout_sec ~url ~headers ~body () =
  request ?clock ?timeout_sec ~method_:`POST ~url ~headers ~body ()
  |> status_and_body

(** POST that keeps the response headers. The MCP transport answers an
    [initialize] with its session id in a header, not the body, so a caller
    opening a session has nothing to read from [post_sync]. *)
let post_response_sync ?clock ?timeout_sec ?max_body_bytes ~url ~headers ~body () =
  request ?clock ?timeout_sec ?max_body_bytes ~method_:`POST ~url ~headers ~body ()
  |> Result.map_error failure_to_string

(** PATCH with structured error handling. *)
let put_sync ?clock ?timeout_sec ~url ~headers ~body () =
  request ?clock ?timeout_sec ~method_:`PUT ~url ~headers ~body ()
  |> status_and_body

let patch_sync ?clock ?timeout_sec ~url ~headers ~body () =
  request ?clock ?timeout_sec ~method_:`PATCH ~url ~headers ~body ()
  |> status_and_body

let delete_sync ?clock ?timeout_sec ?body ~url ~headers () =
  request ?clock ?timeout_sec ~method_:`DELETE ~url ?body ~headers ()
  |> status_and_body

(** GET with structured error handling. *)
let get_response_sync ?clock ?timeout_sec ?max_body_bytes ?resolved_addresses ~url ~headers () =
  request ?clock ?timeout_sec ?max_body_bytes ?resolved_addresses ~method_:`GET ~url
    ~headers ()
  |> Result.map_error failure_to_string

(** GET with structured error handling. *)
let get_sync ?clock ?timeout_sec ?max_body_bytes ~url ~headers () =
  match get_response_sync ?clock ?timeout_sec ?max_body_bytes ~url ~headers () with
  | Ok response -> Ok (response.status, response.body)
  | Error _ as error -> error

(** POST that hands each response body chunk to [on_chunk] as it arrives.

    No wall-clock window: it would cancel a stream that is still delivering
    bytes, which is the case this exists to serve.
    The bound is [idle_timeout_sec], enforced per chunk inside the pool.

    [idle_timeout_sec] is required rather than defaulted. A tolerable silence
    depends on the protocol being streamed — a keeper turn goes quiet for as
    long as the tool it is running takes — and this module cannot know it.
    [retention] is required for the same reason: only the caller knows
    whether it decodes the whole body once the stream ends. *)
let post_stream ~retention ~clock ~idle_timeout_sec ~url ~headers ~body ~on_chunk () =
  request_stream ~retention ~clock ~idle_timeout_sec ~method_:`POST ~url ~headers
    ~body ~on_chunk ()
  |> Result.map_error failure_to_string

(** GET that hands each response body chunk to [on_chunk] as it arrives,
    for a server-sent event stream a client subscribes to rather than
    requests: the observer feed at [GET /mcp?sse_kind=observer]. Same
    contract as {!post_stream}: no wall-clock cap, [idle_timeout_sec] bounds
    silence, and the caller chooses that bound because only it knows how
    long the stream it is reading is allowed to go quiet. The body is not
    kept: a subscription stays open for hours and [on_chunk] is its only
    reader. *)
let get_stream ~clock ~idle_timeout_sec ~url ~headers ?on_response ~on_chunk () =
  request_stream ~retention:Pool.Discard_body ~clock ~idle_timeout_sec ~method_:`GET
    ~url ~headers ?on_response ~on_chunk ()
  |> Result.map_error failure_to_string

(* ── Observability ────────────────────────────────────────────────── *)

(** Return all domain pools created so far.
    Used by [Pool_metrics] to aggregate counters across domains.
    Thread-safe via [Stdlib.Mutex]; only touched during pool creation
    and periodic metrics export, never on the request hot path. *)
let all_domain_pools () : (int * Pool.t) list =
  Stdlib.Mutex.lock all_pools_mu;
  let pools = !all_pools in
  Stdlib.Mutex.unlock all_pools_mu;
  pools

module Pool = Pool
module Www_authenticate = Www_authenticate
