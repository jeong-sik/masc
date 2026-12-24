let ttl_sec = 10.0
let raw_limit = 1000

type entry =
  { refreshed_at : float
  ; value : Yojson.Safe.t
  ; base_path : string
  ; workspace_path : string
  ; public_parents : Board_activity_access.proof
  }

type cache = entry option Atomic.t

let make_cache () : cache = Atomic.make None

let still_public (config : Workspace.config) entry =
  String.equal entry.base_path config.base_path
  && String.equal entry.workspace_path config.workspace_path
  && Board_activity_access.is_current entry.public_parents
;;

let fresh_value ~(config : Workspace.config) ~now ~ttl ~(cache : cache) =
  match Atomic.get cache with
  | Some entry ->
    let age = now -. entry.refreshed_at in
    if age >= 0.0 && age < ttl && still_public config entry then Some entry.value else None
  | None -> None
;;

let refresh ~(config : Workspace.config) ~now ~ttl ~(cache : cache) compute =
  match fresh_value ~config ~now:(now ()) ~ttl ~cache with
  | Some value -> value
  | None ->
    let previous = Atomic.get cache in
    let reader = Board_activity_access.create () in
    (match compute ~keep:(Board_activity_access.keep reader) with
     | value ->
       Atomic.set cache (Some
         { refreshed_at = now (); value; base_path = config.base_path
         ; workspace_path = config.workspace_path
         ; public_parents = Board_activity_access.proof reader });
       value
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn ->
       (match previous with
        | Some entry when still_public config entry -> entry.value
        | Some _ | None -> raise exn))
;;

let shared = make_cache ()
let mutex = Cross_context_mutex.create ()

let kept config = fresh_value ~config ~now:(Unix.gettimeofday ()) ~ttl:ttl_sec ~cache:shared

let read config =
  match kept config with
  | Some value -> value
  | None ->
    Cross_context_mutex.with_lock mutex (fun () ->
      refresh ~config ~now:Unix.gettimeofday ~ttl:ttl_sec ~cache:shared (fun ~keep ->
        Activity_graph.recent_json_response config ~raw_limit ~keep ()))
;;

let invalidate ~base_path =
  Lockfree_atomic.update shared (function
    | Some entry -> if String.equal entry.base_path base_path then None else Some entry
    | None -> None)
;;

module For_testing = struct
  type nonrec cache = cache
  let make_cache = make_cache
  let refresh = refresh
end
