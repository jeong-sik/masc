(** Rate Limiting for masc

    Provides token bucket rate limiting per client/agent.

    The numbers live in the runtime.toml this masc build carries, under
    [transport], and nowhere else; [Env_config.Rate_bucket] reads them. This
    module used to restate them, and the three copies drifted: the doc here
    said 20 while the module constant said 60 and the environment default
    said 100. Whichever one a reader trusted, two of them were wrong.

    - MASC_RATE_LIMIT / MASC_RATE_BURST — one bucket per client address
    - MASC_AGENT_RATE_LIMIT / MASC_AGENT_RATE_BURST — per-agent bucket
    - [transport] rate_limit_max_entries / rate_limit_full_entry_max_age_sec —
      the bucket table bound, read from [Env_config.RateLimit] when a limiter
      is made

    @since 0.4.0
*)

module StringMap = Set_util.StringMap

(** {1 Token Bucket Algorithm} *)

type bucket = {
  tokens: float;
  last_update: float;
}

type t = {
  rate: float;
  burst: int;
  max_entries: int;
  full_entry_max_age_s: float;
  buckets: bucket StringMap.t ref;
  mutex: Eio.Mutex.t;
}

(** {1 Configuration} *)

let rate_of_config () = Env_config.Rate_bucket.rate ()

let burst_of_config () = Env_config.Rate_bucket.burst ()

let agent_rate_of_config () = Env_config.Rate_bucket.agent_rate ()

let agent_burst_of_config () = Env_config.Rate_bucket.agent_burst ()

(** {1 Limiter Creation} *)

(* [rate] and [burst] are required: a default here would be a second place
   declaring the numbers, which is how the three copies drifted apart. The
   table bound is read here, when the limiter is made: the global limiters are
   made on first use, after the boot load, so the workspace's file reaches it. *)
let create ~rate ~burst () =
  {
    rate;
    burst;
    max_entries = Env_config.RateLimit.max_entries ();
    full_entry_max_age_s = Env_config.RateLimit.full_entry_max_age_seconds ();
    buckets = ref StringMap.empty;
    mutex = Eio.Mutex.create ();
  }

let rate t = t.rate
let burst t = t.burst

let create_of_config () =
  create ~rate:(rate_of_config ()) ~burst:(burst_of_config ()) ()

let create_agent_of_config () =
  create ~rate:(agent_rate_of_config ()) ~burst:(agent_burst_of_config ()) ()

(** {1 Rate Checking} *)

let with_lock limiter f =
  Eio.Mutex.use_rw ~protect:true limiter.mutex (fun () -> f ())

let evict_if_full limiter ~now buckets =
  if StringMap.cardinal buckets < limiter.max_entries then buckets
  else
    let pruned =
      StringMap.filter
        (fun _ bucket -> now -. bucket.last_update <= limiter.full_entry_max_age_s)
        buckets
    in
    if StringMap.cardinal pruned < limiter.max_entries then pruned
    else
      let oldest =
        StringMap.fold
          (fun k b acc ->
            match acc with
            | None -> Some (k, b.last_update)
            | Some (_, ts) when b.last_update < ts -> Some (k, b.last_update)
            | Some _ -> acc)
          pruned None
      in
      match oldest with
      | None -> pruned
      | Some (oldest_key, _) -> StringMap.remove oldest_key pruned

let refilled_tokens limiter bucket ~now =
  let elapsed = Float.max 0.0 (now -. bucket.last_update) in
  let new_tokens = Float.max 0.0 (bucket.tokens +. (elapsed *. limiter.rate)) in
  Float.min (float_of_int limiter.burst) new_tokens

let check limiter ~key =
  with_lock limiter (fun () ->
    let now = Time_compat.now () in
    (* The map already rebinds on every write, so the bucket is stored once
       with its post-refill state instead of being inserted and then mutated. *)
    let existing = StringMap.find_opt key !(limiter.buckets) in
    let bucket = match existing with
      | Some b -> b
      | None -> { tokens = float_of_int limiter.burst; last_update = now }
    in
    let refilled = refilled_tokens limiter bucket ~now in
    let granted = refilled >= 1.0 in
    let tokens = Float.max 0.0 (if granted then refilled -. 1.0 else refilled) in
    let base_map =
      match existing with
      | Some _ -> !(limiter.buckets)
      | None -> evict_if_full limiter ~now !(limiter.buckets)
    in
    limiter.buckets :=
      StringMap.add key { tokens; last_update = now } base_map;
    granted
  )

let remaining limiter ~key =
  with_lock limiter (fun () ->
    let now = Time_compat.now () in
    match StringMap.find_opt key !(limiter.buckets) with
    | Some b ->
        let current = int_of_float (refilled_tokens limiter b ~now) in
        max 0 (min limiter.burst current)
    | None -> limiter.burst
  )

(** {1 Cleanup} *)

let cleanup limiter ~older_than_seconds =
  with_lock limiter (fun () ->
    let now = Time_compat.now () in
    let threshold = now -. float_of_int older_than_seconds in
    let to_remove = StringMap.fold (fun key bucket acc ->
      if bucket.last_update <= threshold then key :: acc
      else acc
    ) !(limiter.buckets) [] in
    limiter.buckets := List.fold_left (fun m k -> StringMap.remove k m) !(limiter.buckets) to_remove;
    List.length to_remove
  )

(** {1 Global Instance}

    Uses [Eio.Lazy] for fiber-safe initialization.
    [cancel:`Protect] ensures init completes even if forcing fiber is cancelled. *)

let global = Eio.Lazy.from_fun ~cancel:`Protect create_of_config

let check_global ~key =
  check (Eio.Lazy.force global) ~key

let remaining_global ~key =
  remaining (Eio.Lazy.force global) ~key

(** {1 Per-Agent Global Instance}

    A separate token-bucket limiter keyed by resolved agent name or bearer
    token hash.  Uses lower defaults than the per-IP global limiter so that a
    single agent cannot starve others even if they share the same egress IP. *)

let agent_global =
  Eio.Lazy.from_fun ~cancel:`Protect create_agent_of_config

let check_agent_global ~key =
  check (Eio.Lazy.force agent_global) ~key

let remaining_agent_global ~key =
  remaining (Eio.Lazy.force agent_global) ~key

(** {1 Automatic Cleanup Loop} *)

(** Start a background fiber that periodically cleans up stale rate limit buckets.
    Call this once at server startup with the main switch. *)
let start_cleanup_loop ~sw ~clock ?(label = "rate-limit")
    ?(interval=Env_config.RateLimit.cleanup_interval_seconds ()) limiter =
  Eio.Fiber.fork ~sw (fun () ->
    let rec loop () =
      Eio.Time.sleep clock interval;
      (try
         let older_than_seconds =
           int_of_float (Env_config.RateLimit.entry_max_age_seconds ())
         in
         let removed = cleanup limiter ~older_than_seconds in
         if removed > 0 then
           Log.Misc.info "Cleaned up %d stale %s buckets" removed label
       with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | exn ->
         Log.Misc.warn
           "rate_limit cleanup iteration failed for %s limiter: %s"
           label
           (Printexc.to_string exn));
      loop ()
    in
    loop ()
  )

(** {1 HTTP Helpers} *)

let headers limiter ~key =
  let remaining = remaining limiter ~key in
  [
    ("X-RateLimit-Limit", string_of_int limiter.burst);
    ("X-RateLimit-Remaining", string_of_int remaining);
  ]

let too_many_requests_body () =
  {|{"error":"Too Many Requests","message":"Rate limit exceeded"}|}

let too_many_agent_requests_body () =
  {|{"error":"Too Many Requests","message":"Per-agent rate limit exceeded"}|}

let headers_global ~key =
  headers (Eio.Lazy.force global) ~key

let headers_agent_global ~key =
  headers (Eio.Lazy.force agent_global) ~key

(** {1 Client Address Key Extraction} *)

(** Convert an [Eio.Net.Sockaddr.stream] to a rate-limit key string.
    For TCP connections the key is the client IP address (dotted-decimal for
    IPv4, colon-hex for IPv6).  Unix-domain sockets use a "unix:" prefix so
    they never collide with TCP keys.  The port is excluded so that all
    connections from the same host share one rate-limit bucket. *)
let key_of_sockaddr (client_addr : Eio.Net.Sockaddr.stream) =
  match client_addr with
  | `Tcp (ip, _) -> Fmt.str "%a" Eio.Net.Ipaddr.pp ip
  | `Unix path -> "unix:" ^ Filename.basename path

(** {1 Agent Key Extraction} *)

(** Derive a stable per-agent rate-limit key from either a bearer token
    (preferred — uses the first 32 hex chars of its SHA-256 to avoid storing
    the raw credential) or an agent-name string.  Returns [None] when neither
    is provided (anonymous / loopback request). *)
let agent_key_of_token_or_name ?token ?agent_name () =
  match token with
  | Some t when t <> "" ->
      (* Use the first 32 hex chars (16 bytes, 128 bits) of the token's SHA-256
         digest as the rate-limit key.  This is sufficient for identifying
         distinct clients in a rate-limit bucket table while avoiding storage of
         raw credentials.  The reduced entropy (vs. 256 bits) is intentional and
         acceptable for a best-effort rate-limit use case: in the negligible
         collision scenario two distinct tokens would share a bucket, which is
         safe (one may consume the other's quota) but not a security hazard.
         SHA-256 hex is always 64 chars, so String.sub 0 32 is safe. *)
      let digest = Agent_core_sha256.(to_hex (digest_string t)) in
      Some ("token:" ^ String.sub digest 0 32)
  | _ ->
      (match agent_name with
       | Some name when name <> "" -> Some ("agent:" ^ name)
       | _ -> None)

(** {1 Global Startup Helper} *)

(** Start the global rate-limit cleanup loops.  Call once at server startup.
    Starts loops for both the per-IP global limiter and the per-agent limiter. *)
let start_global_cleanup_loop ~sw ~clock =
  start_cleanup_loop ~sw ~clock ~label:"ip" (Eio.Lazy.force global);
  start_cleanup_loop ~sw ~clock ~label:"agent" (Eio.Lazy.force agent_global)

(** {1 Testing} *)

module For_testing = struct
  type stored_bucket = { tokens : float; last_update : float }

  let stored_bucket limiter ~key =
    with_lock limiter (fun () ->
      match StringMap.find_opt key !(limiter.buckets) with
      | Some (b : bucket) -> Some { tokens = b.tokens; last_update = b.last_update }
      | None -> None)

  let stored_agent_global_bucket ~key =
    stored_bucket (Eio.Lazy.force agent_global) ~key

  let global () = Eio.Lazy.force global
  let agent_global () = Eio.Lazy.force agent_global

  (* The same steps [check] takes for one call made at [at]: a missing bucket
     starts full at [at], the refill is [refilled_tokens], and a grant takes
     one token. *)
  let tokens_after_one_check limiter ~before ~at =
    let start : bucket =
      match before with
      | Some { tokens; last_update } -> { tokens; last_update }
      | None -> { tokens = float_of_int limiter.burst; last_update = at }
    in
    let refilled = refilled_tokens limiter start ~now:at in
    Float.max 0.0 (if refilled >= 1.0 then refilled -. 1.0 else refilled)

  let checked_exactly_once limiter ~key ~before =
    match stored_bucket limiter ~key with
    | None -> false
    | Some after ->
        let moved =
          match before with
          | None -> true
          | Some b -> after.last_update > b.last_update
        in
        moved
        && Float.equal after.tokens
             (tokens_after_one_check limiter ~before ~at:after.last_update)
end
