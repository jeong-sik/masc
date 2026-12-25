type plan =
  { limit : int
  ; fixed : int
  ; shared_pool : int
  ; read_pool : int
  ; execution_codec : int
  }

type error =
  | Override_exceeds_limit of
      { override : int
      ; limit : int
      ; fixed : int
      ; read_pool : int
      ; execution_codec : int
      }

(* The codec runtime encodes and decodes execution events. With six workers
   it ran no fiber in a 60 s rtev_fibers window on 2026-10-27 (21:52 KST),
   while its idle domains reached 61% of stop-the-world barriers last. Two
   keep two codec jobs in parallel. *)
let execution_codec_domains = 2

(* HTTP reads, including GraphQL resolvers and response compression. With
   only two read workers a pair of slow GraphQL/dashboard reads saturates the
   pool (measured 2.0/2.0 in-flight with 1.26 s queue wait while the 8-domain
   shared pool averaged 1.05 busy workers). Give the read pool four domains
   when the host has room, stepping down to two and then one on smaller hosts
   so the shared pool keeps [shared_pool_kept_first] workers. *)
let read_pool_domains = 4

let read_pool_fallback_domains = 2

(* Background work keeps at least two workers before optional extra workers
   go to the codec runtime or the read pool. *)
let shared_pool_kept_first = 2

let limit ~recommended = Int.max 1 (recommended - 1)
let room ~recommended ~fixed = limit ~recommended - fixed

let plan ~recommended ~fixed ~override =
  let room = room ~recommended ~fixed in
  let limit = limit ~recommended in
  (* Short of room, the read pool steps down from 4 to 2 first, then the codec
     runtime gives up its second domain, then the read pool drops to 1; each
     pool keeps one worker even on a host too small for the limit, so the
     largest shared pool is never below 1. *)
  let execution_codec =
    if room >= shared_pool_kept_first + read_pool_fallback_domains + execution_codec_domains
    then execution_codec_domains
    else 1
  in
  let read_pool =
    if room >= shared_pool_kept_first + read_pool_domains + execution_codec
    then read_pool_domains
    else if room >= shared_pool_kept_first + read_pool_fallback_domains + execution_codec
    then read_pool_fallback_domains
    else 1
  in
  let largest_shared_pool = Int.max 1 (room - execution_codec - read_pool) in
  match override with
  | Some override when override > largest_shared_pool ->
    Error (Override_exceeds_limit { override; limit; fixed; read_pool; execution_codec })
  | Some shared_pool -> Ok { limit; fixed; shared_pool; read_pool; execution_codec }
  | None ->
    Ok { limit; fixed; shared_pool = largest_shared_pool; read_pool; execution_codec }

let total t = t.fixed + t.shared_pool + t.read_pool + t.execution_codec
let within_limit t = total t <= t.limit

let error_to_string = function
  | Override_exceeds_limit { override; limit; fixed; read_pool; execution_codec } ->
    Printf.sprintf
      "operator.executor_domain_count = %d in runtime.toml, with %d fixed, %d read pool and \
       %d execution codec domains, makes %d, above the limit of %d \
       (Domain.recommended_domain_count () - 1); set it to %d or less"
      override fixed read_pool execution_codec
      (override + fixed + read_pool + execution_codec)
      limit
      (Int.max 1 (limit - fixed - read_pool - execution_codec))
