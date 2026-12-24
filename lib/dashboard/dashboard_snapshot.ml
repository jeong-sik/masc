type tools_projection = {
  base_path : string;
  workspace_path : string;
  masc_root : string;
  json : Yojson.Safe.t;
  etag : string;
  encoded : Http_response_payload.prepared;
}

type tools_result =
  | Tools_pending of Yojson.Safe.t
  | Tools_ready of Yojson.Safe.t
  | Tools_error of Yojson.Safe.t

let make_tools_projection ~(config : Workspace.config) json =
  let raw = Yojson.Safe.to_string json in
  { base_path = config.base_path; workspace_path = config.workspace_path;
    masc_root = Workspace.masc_dir config; json;
    etag = Http_server_eio.Response.weak_etag_value raw;
    encoded = Http_response_payload.prepare raw }
;;

type publisher = {
  config : Workspace.config;
  masc_root : string;
  is_current : unit -> bool;
  tools : tools_projection option Atomic.t;
}
type tools_update = { publisher : publisher; projection : tools_projection }
let active : publisher option Atomic.t = Atomic.make None

let activate ~config ~is_current =
  let publisher = { config; masc_root = Workspace.masc_dir config; is_current;
    tools = Atomic.make None } in
  Atomic.set active (Some publisher);
  publisher
;;

let rec retire publisher =
  let observed = Atomic.get active in
  match observed with
  | None -> ()
  | Some current ->
      if current == publisher && not (Atomic.compare_and_set active observed None)
      then retire publisher
;;

let current_tools publisher =
  let tools = Atomic.get publisher.tools in
  if publisher.is_current () then tools else None
;;

let tools () = Option.bind (Atomic.get active) current_tools

let publisher_for_config (config : Workspace.config) =
  match Atomic.get active with
  | Some publisher when String.equal publisher.config.base_path config.base_path
      && String.equal publisher.config.workspace_path config.workspace_path
      && String.equal publisher.masc_root (Workspace.masc_dir config) -> Some publisher
  | Some _ | None -> None
;;

let tools_for_config config = Option.bind (publisher_for_config config) current_tools

let () =
  Graphql_runtime_tools_usage.install_published_tools_reader (fun config ->
    Option.map (fun (p : tools_projection) -> p.json) (tools_for_config config))

let prepare_tools publisher json =
  {publisher; projection = make_tools_projection ~config:publisher.config json}
;;

let publish_tools {publisher; projection} =
  Atomic.set publisher.tools (Some projection)
;;

let should_reuse_projection ~now ~ttl ~refreshed_at =
  let age = now -. refreshed_at in age >= 0.0 && age < ttl
;;

type activity_events_entry =
  { refreshed_at : float
  ; value : Yojson.Safe.t
  ; base_path : string
  ; workspace_path : string
  ; public_parents : Board_activity_access.proof
  }

type activity_events_cache = activity_events_entry option Atomic.t

let make_activity_events_cache () : activity_events_cache = Atomic.make None

let refresh_activity_events ~(config : Workspace.config) ~now ~ttl
    ~(cache : activity_events_cache) compute =
  let started_at = now () in
  let still_public entry =
    String.equal entry.base_path config.base_path
    && String.equal entry.workspace_path config.workspace_path
    && Board_activity_access.is_current entry.public_parents
  in
  match Atomic.get cache with
  | Some entry
    when should_reuse_projection
           ~now:started_at
           ~ttl
           ~refreshed_at:entry.refreshed_at
         && still_public entry ->
    entry.value
  | previous ->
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
        | Some entry when still_public entry -> entry.value
        | Some _ -> raise exn
        | None -> raise exn))
;;

let public_activity_cache = make_activity_events_cache ()
let public_activity_mutex = Cross_context_mutex.create ()

let public_activity_events_cached_opt (config : Workspace.config) =
  let started_at = Unix.gettimeofday () in
  match Atomic.get public_activity_cache with
  | Some entry
    when should_reuse_projection
           ~now:started_at
           ~ttl:10.0
           ~refreshed_at:entry.refreshed_at
         && String.equal entry.base_path config.base_path
         && String.equal entry.workspace_path config.workspace_path
         && Board_activity_access.is_current entry.public_parents ->
    Some entry.value
  | Some _ | None -> None
;;

let public_activity_events config =
  match public_activity_events_cached_opt config with
  | Some value -> value
  | None ->
    Cross_context_mutex.with_lock public_activity_mutex (fun () ->
      refresh_activity_events ~config ~now:Unix.gettimeofday ~ttl:10.0
        ~cache:public_activity_cache (fun ~keep ->
          Activity_graph.recent_json_response config ~raw_limit:1000 ~keep ()))
;;

let invalidate_public_activity_events ~base_path =
  Lockfree_atomic.update public_activity_cache (function
    | Some entry -> if String.equal entry.base_path base_path then None else Some entry
    | None -> None)
;;

let reset_for_test () = Atomic.set active None

module For_testing = struct
  type activity_cache = activity_events_cache
  let make_activity_cache = make_activity_events_cache
  let refresh_activity_events = refresh_activity_events
end
