let ttl_sec = 10.0
let raw_limit = 1000

type entry =
  { refreshed_at : float
  ; window : Activity_graph.newest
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

let fresh_window ~(config : Workspace.config) ~now ~cache =
  match Atomic.get cache with
  | Some entry ->
    let age = now -. entry.refreshed_at in
    if age >= 0.0 && age < ttl_sec && still_public config entry then Some entry.window else None
  | None -> None
;;

(* The newest events first and the public ones of them second: a filter inside
   the read would look for older public events and ask the Board about every
   private one on the way. *)
let refresh ~(config : Workspace.config) ~now ~cache =
  match fresh_window ~config ~now:(now ()) ~cache with
  | Some window -> Ok window
  | None ->
    let reader = Board_activity_access.create () in
    Activity_graph.newest config ~limit:raw_limit ~keep:(fun _ -> true) ()
    |> Result.map (fun (newest : Activity_graph.newest) ->
      let window =
        { newest with events = List.filter (Board_activity_access.keep reader) newest.events }
      in
      Atomic.set cache (Some
        { refreshed_at = now (); window; base_path = config.base_path
        ; workspace_path = config.workspace_path
        ; public_parents = Board_activity_access.proof reader });
      window)
;;

let shared = make_cache ()
let mutex = Cross_context_mutex.create ()

let kept config = fresh_window ~config ~now:(Unix.gettimeofday ()) ~cache:shared

let read config =
  match kept config with
  | Some window -> Ok window
  | None ->
    Cross_context_mutex.with_lock mutex (fun () ->
      refresh ~config ~now:Unix.gettimeofday ~cache:shared)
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
