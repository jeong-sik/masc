open Server_auth
module Http = Http_server_eio

open Result.Syntax
let error_json message = Server_refusal.json message
let decode_body body =
  try match Yojson.Safe.from_string body with
    | `Assoc fields as json ->
        let names = List.map fst fields in
        if List.length names = List.length (List.sort_uniq String.compare names)
        then Ok json else Error "duplicate request field"
    | _ -> Error "request body must be a JSON object"
  with Yojson.Json_error detail -> Error ("invalid JSON: " ^ detail)

let decode_slice_query fields =
  let names = List.map fst fields in
  if List.length names <> List.length (List.sort_uniq String.compare names)
  then Error "duplicate query field"
  else
    let rec parse acc = function
      | [] -> Ok (`Assoc (List.rev acc))
      | (name, value) :: rest ->
          let* parsed = match name with
            | "run_id" | "instance_id" | "lane_id" ->
                if String.trim value = "" then Error (name ^ " must not be blank")
                else Ok (`String value)
            | "since" | "until" ->
                (match float_of_string_opt value with
                 | Some value when Float.is_finite value -> Ok (`Float value)
                 | Some _ | None -> Error (name ^ " must be finite Unix seconds"))
            | _ -> Error ("unknown slice parameter: " ^ name) in
          parse ((name, parsed) :: acc) rest
    in
    let* json = parse [] fields in
    match json with
    | `Assoc fields ->
        (match List.assoc_opt "since" fields, List.assoc_opt "until" fields with
         | Some (`Float since), Some (`Float until) when since > until -> Error "since must be <= until"
         | _ -> Ok json)
    | _ -> Error "slice query must be an object"

let respond request reqd = function
  | Ok json -> respond_json_value_with_cors request reqd json
  | Error error ->
      let detail = Lane_addon_operation.error_to_string error in
      let status =
        match error with
        | Lane_addon_operation.Policy_rejected _ -> `Forbidden
        | Lane_addon_operation.Authorization_unread _ -> `Service_unavailable
        | Lane_addon_operation.Request_rejected _ | Lane_addon_operation.Runtime_failed _ -> `Bad_request
      in
      respond_json_value_with_cors ~status request reqd (error_json detail)

let dispatch ?caller ?access ~keeper_caller state operation args =
  Lane_addon_runtime.dispatch
    ?caller ?access ~keeper_caller
    ~config:(Mcp_server.workspace_config state) ~operation args

(* Route errors share [Server_auth.request_error] with the schedule routes. *)
(* The Lane authority of the caller the gate admitted. A request without a
   credential holds none. *)
let source_access () =
  match Server_auth_context.current () with
  | Some { Server_auth_context.caller; _ } ->
    (Lane_addon_visibility.reader_of_request caller).Lane_addon_visibility.access
  | None -> Lane_addon_sources.Unauthenticated

let read_context request =
  match dashboard_actor_resolution_for_request request with
  | Authenticated_actor caller -> (Some caller, source_access ())
  | Anonymous_actor_hint _ -> (None, Lane_addon_sources.Unauthenticated)

let query_fields request =
  Uri.query (Uri.of_string request.Httpun.Request.target)
  |> List.concat_map (fun (name, values) ->
       match values with [] -> [name, ""] | values -> List.map (fun value -> name, value) values)

let decode_inspect_query = function
  | [] | ["include_retained", "true"] -> Ok (Lane_addon_operation.Inspect, `Assoc [])
  | ["include_retained", "false"] -> Ok (Lane_addon_operation.Inspect_live, `Assoc [])
  | ["instance_id", id] when String.trim id <> "" ->
      Ok (Lane_addon_operation.Inspect, `Assoc ["instance_id", `String id])
  | _ -> Error "inspect accepts one instance_id or include_retained=true|false"

let get_inspect = (fun state request reqd ->
    let caller, access = read_context request in
      let result =
        let* operation, args =
          Result.map_error (fun detail -> Lane_addon_operation.Request_rejected detail)
            (decode_inspect_query (query_fields request))
        in
        dispatch ?caller ~access
          ~keeper_caller:(Server_auth_context.keeper_caller ())
          state operation args in
      respond request reqd result)

let get_impact state request reqd =
  let fail status detail =
    respond_json_value_with_cors ~status request reqd (error_json detail) in
  match Server_auth_context.current () with
  | None -> fail `Forbidden "Add-on inspection requires an authenticated caller"
  | Some context ->
      let config = Mcp_server.workspace_config state in
      match Server_addon_impact.read ~config ~context (query_fields request) with
      | Ok json -> respond_json_value_with_cors request reqd json
      | Error Invalid_query -> fail `Bad_request "Expected one non-blank installation_id"
      | Error Unavailable -> fail `Not_found "Installation unavailable"
      | Error Unreadable -> fail `Service_unavailable "Cannot read the installation directory"

(* An engine that does not answer is one wait. After the first control
   timeout the remaining container packages are reported as not asked, so a
   silent engine costs one control timeout here, not one per package row. *)
let engine_silent (error : Lane_addon_worker.error) =
  match error with
  | Control_timed_out _ -> true
  | Invalid_package _ | Docker_failed _ | Engine_failed _ | Engine_fault _
  | Lifecycle _ | Protocol_failed _ | Host_refusal _ | Invalid_observation _
  | Stopped ->
      false

(* Whether the caller asked the engine about each pinned image. *)
type catalog_images = Images_not_asked | Images_checked

(* The catalog is the installed package list and takes no directory: the route
   is Read_auth, so a caller-chosen folder would let every member enumerate
   workspace folder names (#56655). [images=check] is its one parameter. *)
let decode_catalog_query = function
  | [] -> Ok Images_not_asked
  | ["images", "check"] -> Ok Images_checked
  | _ -> Error "package catalog takes no parameters, or images=check alone"

(* A caller that shows whether each pinned image is present asks with
   [images=check]: the catalog then asks the engine the question Attach asks
   ([Lane_addon_worker.inspect_image]) for every
   container package row before the rows are shown, so a package whose pinned
   image the engine lacks is listed with that reason instead of as an installed
   package that fails only at Attach (#57273). That is one engine command
   per row, in sequence.
   A caller that only needs a manifest path, such as the Patchbay trigger
   wizard, asks with no parameter and gets rows without an [image] field and
   without that wait. Manifests are read in the system thread with the
   catalog; only the engine questions wait in the fiber. *)
let package_catalog_payload state fields =
  let* images = decode_catalog_query fields in
  let config = Mcp_server.workspace_config state in
  let render = Lane_addon_catalog.to_json
    ~studio_arguments:(lazy (Server_routes_http_routes_music.declaration_arguments config)) in
  let base_path = config.Workspace.base_path in
  let load ~path = Lane_addon_manifest.load ~path |> Result.map_error Lane_addon_manifest.error_to_string in
  let discover () =
    Lane_addon_catalog.discover ~base_path ~root:(Config_dir_resolver.packages_dir ~base_path)
      ~load_package:(fun ~path -> load ~path
        |> Result.map Lane_addon_catalog.metadata_of_package) in
  match images with
  | Images_not_asked ->
      let* catalog = Systhread_host.run ~label:__FUNCTION__ discover in
      Ok (render catalog)
  | Images_checked ->
      let* catalog, manifests =
        Systhread_host.run ~label:__FUNCTION__ (fun () ->
          let* catalog = discover () in
          Ok (catalog, List.filter_map (function
            | Lane_addon_catalog.Package {manifest_path; _} -> Some (manifest_path, load ~path:manifest_path)
            | Lane_addon_catalog.Issue _ -> None) catalog.Lane_addon_catalog.entries)) in
      let inspector = match state.Mcp_server.proc_mgr, Eio_context.get_clock () with
        | None, _ -> Error "Server process manager unavailable; image inspection was not performed"
        | Some _, Error message -> Error message
        | Some mgr, Ok clock ->
            Ok (mgr, clock, Env_config_runtime.Lane_addon_control.command_timeout_sec ()) in
      let silent = ref None in
      let ask _manifest_path (loaded : (Lane_addon_types.package, string) result) =
        match loaded with
        | Error detail -> Some (Lane_addon_catalog.Image_unverified detail)
        | Ok package ->
            (match package.execution with
             | Lane_addon_types.Host_process _ -> None
             | Lane_addon_types.Container _ ->
                 (match !silent with
                  | Some (id, detail) ->
                      Some (Lane_addon_catalog.Image_unverified
                        (Printf.sprintf "not asked: the engine did not answer for %s (%s)" id detail))
                  | None ->
                      (match inspector with
                       | Error why -> Some (Lane_addon_catalog.Image_unverified why)
                       | Ok (mgr, clock, control_timeout_sec) ->
                           (match Lane_addon_worker.inspect_image ~clock ~control_timeout_sec ~mgr ~package () with
                            | Ok _ -> Some Lane_addon_catalog.Image_available
                            | Error error ->
                                let detail = Lane_addon_worker.error_to_string error in
                                if engine_silent error then silent := Some (package.id, detail);
                                Some (Lane_addon_catalog.Image_unverified detail))))) in
      let answers = List.map (fun (manifest_path, loaded) -> ask manifest_path loaded) manifests in
      Ok (catalog |> Lane_addon_catalog.record_images answers |> render)

let package_preview_payload ~access state fields =
  let* path = match fields with
    | ["manifest_path",path] when String.trim path<>"" -> Ok path
    | _ -> Error "package preview requires one manifest_path" in
  let config = Mcp_server.workspace_config state in
  (* Relative previews are rooted in the active checkout. A catalog row
     carries an absolute path under the shared installed packages root. *)
  let resolve () =
    Lane_addon_manifest.resolve_for_preview ~access
      ~confidential:Server_routes_http_routes_workspace.component_is_confidential
      ~base_path:config.Workspace.base_path ~workspace:config.Workspace.workspace_path path in
  let* path =
    Systhread_host.run ~label:"lane-addon-preview-resolve" resolve
    |> Option.to_result ~none:Lane_addon_manifest.outside_workspace in
  let* package = Systhread_host.run ~label:"lane-addon-preview-load" (fun () -> Lane_addon_manifest.load ~path)
      |> Result.map_error Lane_addon_manifest.error_to_string in
  let execution = match package.execution with
    | Lane_addon_types.Host_process _ -> `Assoc ["kind",`String "host_process"]
    | Container container ->
        let inspection = match state.Mcp_server.proc_mgr, Eio_context.get_clock () with
          | None, _ -> Error "Server process manager unavailable; image inspection was not performed"
          | Some _, Error message -> Error message
          | Some mgr, Ok clock -> Lane_addon_worker.inspect_image
              ~clock ~control_timeout_sec:(Env_config_runtime.Lane_addon_control.command_timeout_sec ())
              ~mgr ~package () |> Result.map_error Lane_addon_worker.error_to_string in
        let image = match inspection with
          | Ok image -> `Assoc ["state",`String "available";
               "digest",`String (Lane_addon_engine.image_digest image)]
          | Error detail -> `Assoc ["state",`String "unverified";"detail",`String detail] in
        `Assoc ["kind",`String "container";"image_name",`String container.image;"image",image] in
  Ok (`Assoc ["manifest_path",`String path;"package",Lane_addon_types.package_to_json package;
              "impact",Lane_addon_impact.preview package;
              "execution_revision",`String (Agent_core_sha256.to_hex (Lane_addon_types.execution_package_revision package));
              "execution",execution])


let get_package_catalog = (fun state request reqd ->
    respond request reqd
      (Result.map_error (fun detail -> Lane_addon_operation.Request_rejected detail)
         (package_catalog_payload state (query_fields request))))

let get_package_preview = (fun state request reqd ->
    let (_ : string option), access = read_context request in
    respond request reqd
      (Result.map_error (fun detail -> Lane_addon_operation.Request_rejected detail)
         (package_preview_payload ~access state (query_fields request))))

let get_slice = (fun state request reqd ->
    let caller, access = read_context request in
      let result =
        let* args =
          Result.map_error (fun detail -> Lane_addon_operation.Request_rejected detail)
            (decode_slice_query (query_fields request))
        in
        dispatch ?caller ~access
          ~keeper_caller:(Server_auth_context.keeper_caller ())
          state Lane_addon_operation.Slice args in
      respond request reqd result)

let action_status_response ~config ~access ~keeper_caller fields =
  match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
  | ["instance_id", instance_id; "request_id", request_id]
      when String.trim instance_id <> "" && String.trim request_id <> "" ->
      let+ receipt, _ = Lane_addon_runtime.lookup_action ~config ~access ~keeper_caller ~instance_id ~request_id in
      (match receipt with
       | Some value -> `OK, value
       | None ->
           Server_refusal.make ~fields:["instance_id", `String instance_id; "incarnation", `String instance_id;
                                        "request_id", `String request_id]
             Server_refusal.Code.(Lane_addon Action_not_recorded)
             "No action was recorded for this worker and request. Reuse the same request id if submitting again."
           |> Server_refusal.to_status_and_json)
  | _ -> Error (Lane_addon_operation.Request_rejected "action status requires exactly instance_id and request_id")

let get_action state request reqd =
  let _, access = read_context request in
  match action_status_response ~config:(Mcp_server.workspace_config state) ~access
          ~keeper_caller:(Server_auth_context.keeper_caller ()) (query_fields request) with
  | Ok (status, value) ->
      respond_no_store_json_value ~status ~cors:(admitted_cors_headers request) request reqd value
  | Error error -> respond request reqd (Error error)

(* Use the source binding's kind table so a new kind must say whether it has a
   current screen before the live route can decode it. *)
let screen_source_kind machine =
  Lane_addon_sources.(kind_to_string (kind_of_machine machine))

type since = { count : int; incarnation : string }

(* Each name once, and only the names the route reads. *)
let known_query_fields ~route ~known fields =
  let names = List.map fst fields in
  if List.length names <> List.length (List.sort_uniq String.compare names)
  then Error "duplicate query field"
  else
    match List.find_opt (fun name -> not (List.mem name known)) names with
    | Some name -> Error ("unknown " ^ route ^ " parameter: " ^ name)
    | None -> Ok ()

let decode_live_source = function
  | None -> Error "live requires source_kind"
  | Some raw ->
      (match Lane_addon_sources.kind_of_string raw with
       | None -> Error ("unknown source_kind: " ^ raw)
       | Some kind ->
           (match Lane_addon_sources.machine_of_kind kind with
            | Some machine -> Ok machine
            | None ->
                Error
                  (raw ^ " has no screen to watch; live accepts "
                   ^ String.concat " and " (List.map screen_source_kind Machine_lane.all))))

(* Decimal digits only: int_of_string_opt also reads 0x10 and 1_000.
   Digits it still cannot read overflow an int. *)
let decode_change_count ~name value =
  if value = "" || not (String.for_all (function '0' .. '9' -> true | _ -> false) value)
  then Error (name ^ " must be a nonnegative decimal integer")
  else match int_of_string_opt value with
    | Some count -> Ok count
    | None -> Error (name ^ " is too large to be a change count")

let decode_live_query fields =
  let* () = known_query_fields ~route:"live" ~known:["source_kind"; "since"; "incarnation"] fields in
  let* source = decode_live_source (List.assoc_opt "source_kind" fields) in
  let* since = match List.assoc_opt "since" fields, List.assoc_opt "incarnation" fields with
    | None, None -> Ok None
    | Some _, Some "" -> Error "incarnation must be non-empty"
    | Some value, Some incarnation ->
        let* count = decode_change_count ~name:"since" value in
        Ok (Some { count; incarnation })
    | Some _, None | None, Some _ ->
        Error "since and incarnation come together: a count alone can repeat after a server restart" in
  Ok (source, since)

let marked_json source state ~count ~incarnation =
  [ "source_kind", `String (screen_source_kind source); "state", `String state
  ; "change_count", `Int count; "incarnation", `String incarnation ]

let no_machine_json source =
  `Assoc [ "source_kind", `String (screen_source_kind source); "state", `String "no_machine" ]

type live_answer = Answered of Yojson.Safe.t | Needs_locked_read

(* Both lanes publish the same three states. A running machine cannot answer
   unchanged from a mark it published before finishing the current run. *)
type screen_publication = since Machine_live_publication.t

let answer_from_publication source ~since = function
  | Machine_live_publication.No_screen -> Answered (no_machine_json source)
  | Machine_live_publication.Stable { count; incarnation } ->
      (match since with
       | Some seen when seen.count = count && String.equal seen.incarnation incarnation ->
           Answered (`Assoc (marked_json source "unchanged" ~count ~incarnation))
       | Some _ | None -> Needs_locked_read)
  | Machine_live_publication.Running _ -> Needs_locked_read

(* One machine frame is the same bytes for every watcher until the worker
   publishes the next observation. Building and compressing those bytes per
   request made each guest's 300 ms poll re-read, re-serialize and gzip the
   whole 1.2 MB frame JSON. A frame is now parsed once per published blob,
   built once per observation by whichever request comes first (the others
   wait for the same result), and each encoding is made only when a client
   first asks for it. *)
type encoded = string * (string * string) list

type live_frame = {
  etag : string;
  identity : string;
  zstd : encoded Eio.Lazy.t;
  gzip : encoded Eio.Lazy.t;
  stream_event : string Eio.Lazy.t;
}

(* What a live read found, before any HTTP encoding: a small answer, or the
   complete frame of the current observation. *)
type live_read =
  | Live_no_worker
  | Live_no_screen of Yojson.Safe.t
  | Live_unchanged of Yojson.Safe.t
  | Live_superseded
  | Live_full of { blob : Lane_addon_types.evidence; blob_bytes : int; screen : Yojson.Safe.t;
                   picture : Lane_addon_sources.machine_screen; max_bytes : int;
                   mark : since; evidence : Lane_addon_types.evidence list;
                   fields : (string * Yojson.Safe.t) list; observation_seq : int; refreshing : bool }

let no_worker_message = "No attached shared machine worker is available"
let superseded_message = "machine observation changed while reading its screen"

let observed_fields fields ~observation_seq ~refreshing =
  fields @ [ "observation_seq", `Int observation_seq; "refreshing", `Bool refreshing ]

type frame_cache = {
  blob : Lane_addon_types.evidence;
  blob_bytes : int;
  screen : Yojson.Safe.t;
  frame : ((int * bool) * live_frame Eio.Lazy.t) option;
}

(* One entry per workspace and machine: only the frame its worker publishes
   now is worth keeping. Blobs are content-addressed, so a hit is exactly
   what a fresh read would give. *)
let frame_caches : ((string * Machine_lane.t) * frame_cache) list Atomic.t = Atomic.make []

let cached_frame key = List.assoc_opt key (Atomic.get frame_caches)

(* Keep a newly read blob unless the same blob is already cached, so a racing
   first read does not drop a frame another request just started building. *)
let rec remember_screen key ~blob ~blob_bytes ~screen =
  let current = Atomic.get frame_caches in
  match List.assoc_opt key current with
  | Some cached when cached.blob = blob -> ()
  | Some _ | None ->
      let next = (key, { blob; blob_bytes; screen; frame = None }) :: List.remove_assoc key current in
      if not (Atomic.compare_and_set frame_caches current next) then
        remember_screen key ~blob ~blob_bytes ~screen

let encode_lazily identity encoding =
  Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      Http_response_payload.compress_encoded_body encoding identity))

let stream_event_type = "machine_frame"

let build_frame ~fields ~observation_seq ~refreshing =
  let identity, etag = Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    let identity = Yojson.Safe.to_string (`Assoc (observed_fields fields ~observation_seq ~refreshing)) in
    identity, Http.Response.weak_etag_value identity) in
  { etag; identity
  ; zstd = encode_lazily identity Http_response_payload.Prefer_zstd
  ; gzip = encode_lazily identity Http_response_payload.Prefer_gzip
  ; stream_event = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        Sse_wire.format_event ~event_type:stream_event_type identity)) }

let live_frame key ~blob ~blob_bytes ~screen ~fields ~observation_seq ~refreshing =
  let wanted = (observation_seq, refreshing) in
  let rec claim () =
    let current = Atomic.get frame_caches in
    match List.assoc_opt key current with
    | Some { blob = cached_blob; frame = Some (cached_key, frame); _ }
      when cached_blob = blob && cached_key = wanted -> frame
    | Some _ | None ->
        let frame = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
          build_frame ~fields ~observation_seq ~refreshing) in
        let entry = { blob; blob_bytes; screen; frame = Some (wanted, frame) } in
        let next = (key, entry) :: List.remove_assoc key current in
        if Atomic.compare_and_set frame_caches current next then frame else claim () in
  Eio.Lazy.force (claim ())

let select_live_frame ~accept_encoding frame =
  match Http_response_payload.negotiate_encoding accept_encoding with
  | Http_response_payload.Prefer_zstd -> Eio.Lazy.force frame.zstd
  | Http_response_payload.Prefer_gzip -> Eio.Lazy.force frame.gzip
  | Http_response_payload.Identity_only -> frame.identity, [ Http_response_payload.vary_accept_encoding ]

let live_read ~config source ~since =
  let name = Machine_lane.screen_tool_name source in
  let* snapshot = Lane_addon_exports.observation_for_export ~config
    ~access:Lane_addon_sources.Unauthenticated ~name
    |> Result.map_error Lane_addon_exports.export_refusal_message in
  match snapshot with
  | None -> Ok Live_no_worker
  | Some snapshot ->
      let references = List.filter_map (fun (row : Lane_addon_types.row) ->
        Option.map (fun value -> row.evidence,value) (List.assoc_opt "machine_live" row.fields)) snapshot.output.rows in
      let cache_key = (Workspace.masc_dir config, source) in
      let* evidence, blob, blob_bytes, screen = match references with
        | [evidence,value] ->
            let* reference = Lane_addon_types.evidence_of_json value in
            let* () = if List.mem reference evidence then Ok () else Error "machine screen is not declared as row evidence" in
            (match cached_frame cache_key with
             | Some cached when cached.blob = reference && cached.blob_bytes <= snapshot.max_bytes ->
                 Ok (evidence, reference, cached.blob_bytes, cached.screen)
             | Some _ | None ->
                 let store = Lane_addon_store.of_config config in
                 (* The digest check and parse of a screen blob run on the
                    system-thread host rather than on the domain serving
                    HTTP, as [Systhread_host] intends (#46410). *)
                 let* blob_bytes, screen = Systhread_host.run ~label:"machine-live-screen" (fun () ->
                   let* bytes = Lane_addon_store.read_blob ~max_bytes:snapshot.max_bytes store reference in
                   match Yojson.Safe.from_string bytes with
                   | screen -> Ok (String.length bytes, screen)
                   | exception Yojson.Json_error detail -> Error detail) in
                 remember_screen cache_key ~blob:reference ~blob_bytes ~screen;
                 Ok (evidence, reference, blob_bytes, screen))
        | _ -> Error "worker observation does not provide one machine screen reference" in
      (* Blob I/O yields: an installation can detach or publish a newer frame
         before these bytes return. Only publish the still-current observation. *)
      let* current = Lane_addon_exports.observation_for_export ~config
        ~access:Lane_addon_sources.Unauthenticated ~name
        |> Result.map_error Lane_addon_exports.export_refusal_message in
      (match current with
       | Some current when current.instance_id = snapshot.instance_id
                           && current.observation_seq = snapshot.observation_seq ->
      let refreshing = snapshot.refreshing || current.refreshing in
      let observed fields = `Assoc (observed_fields fields
        ~observation_seq:snapshot.observation_seq ~refreshing) in
      (match screen with
       | `Assoc fields when List.assoc_opt "source_kind" fields = Some (`String (screen_source_kind source)) ->
           (match List.assoc_opt "state" fields with
            | Some (`String "no_machine") -> Ok (Live_no_screen (observed fields))
            | Some (`String "changed") ->
                (match List.assoc_opt "change_count" fields, List.assoc_opt "incarnation" fields,
                       List.assoc_opt "screen" fields with
                 | Some (`Int count), Some (`String incarnation), Some picture
                   when count >= 0 && incarnation <> "" ->
                     (* Workers retain the screen as a PNG blob of its own
                        (#49804). The frame JSON carries its size and
                        reference; the screen route serves the PNG. *)
                     let* picture = Lane_addon_sources.machine_screen_of_json picture in
                     let* () = if List.mem picture.Lane_addon_sources.png evidence then Ok ()
                       else Error "machine screen PNG is not declared as row evidence" in
                     let publication = if refreshing then
                       Machine_live_publication.Running {count;incarnation}
                       else Machine_live_publication.Stable {count;incarnation} in
                     (match answer_from_publication source ~since publication with
                      | Needs_locked_read ->
                          Ok (Live_full { blob; blob_bytes; screen; picture; max_bytes = snapshot.max_bytes;
                                          fields; mark = {count; incarnation}; evidence;
                                          observation_seq = snapshot.observation_seq; refreshing })
                      | Answered (`Assoc unchanged) ->
                          Ok (Live_unchanged (observed (unchanged @ (match List.assoc_opt "activity" fields with
                            | None -> [] | Some activity -> ["activity",activity]))))
                      | Answered json -> Ok (Live_unchanged json))
                 | _ -> Error "invalid worker machine screen snapshot")
            | _ -> Error "worker observation must contain a complete machine screen")
       | _ -> Error "worker observation does not provide one matching machine screen")
       | Some _ | None -> Ok Live_superseded)

type stream_sample =
  | No_machine of string
  | Unchanged
  | Superseded
  | Frame of { mark : since; event : string }

let stream_sample ~config source ~since =
  let event json = No_machine (Sse_wire.format_event_yojson ~event_type:stream_event_type json) in
  Result.bind (live_read ~config source ~since) (function
    | Live_no_worker -> Ok (event (no_machine_json source))
    | Live_no_screen json -> Ok (event json)
    | Live_unchanged _ -> Ok Unchanged
    | Live_superseded -> Ok Superseded
    (* A worker that is running may still be publishing the previous completed
       frame. Its existing mark already names the bytes seen by this viewer. *)
    | Live_full { mark; _ } when since = Some mark -> Ok Unchanged
    | Live_full { blob; blob_bytes; screen; fields; mark; observation_seq; refreshing;
                  picture = _; max_bytes = _; evidence = _ } ->
        let key = (Workspace.masc_dir config, source) in
        let frame = live_frame key ~blob ~blob_bytes ~screen ~fields ~observation_seq ~refreshing in
        Ok (Frame { mark; event = Eio.Lazy.force frame.stream_event }))

(* An invited Player holds CanPlayMachine and no CanReadState: it watches
   the machine here and reads nothing else. Workers and Admins hold both. *)
(* A terminal that just changed the machine names the workspace it read, so a
   server swapped onto the same port between the change and this read answers
   409 instead of handing its picture to the wrong view. Both fields or neither;
   the live query decoder never sees them. *)
let live_workspace_precondition ~config fields =
  let names = ["expected_base_path"; "expected_masc_root"] in
  let expected, rest = List.partition (fun (name, _) -> List.mem name names) fields in
  match expected with
  | [] -> Ok rest
  | _ ->
    (match List.assoc_opt "expected_base_path" expected, List.assoc_opt "expected_masc_root" expected with
     | Some base, Some root when List.length expected = 2 ->
       let precondition =
         `Assoc [ "expected_workspace", `Assoc [ "base_path", `String base; "masc_root", `String root ] ] in
       (match Workspace.validate_expected_workspace ~config precondition with
        | Ok _ -> Ok rest
        | Error Workspace.Invalid_workspace_precondition ->
          Error (`Bad_request, "invalid expected_workspace precondition")
        | Error Workspace.Workspace_precondition_failed ->
          Error (`Conflict, "workspace precondition failed"))
     | _ -> Error (`Bad_request, "expected_base_path and expected_masc_root go together"))

let respond_live_frame request reqd frame =
  let extra_headers = Server_auth.admitted_cors_headers request in
  let scoped_etag = Http.Response.scope_weak_etag frame.etag in
  let validator =
    ("etag", scoped_etag)
    :: ("cache-control", Http.Response.effective_json_revalidate_cache_control ())
    :: Http.Response.caller_vary_headers ()
  in
  match Httpun.Headers.get request.Httpun.Request.headers "if-none-match" with
  | Some client_tag when Http.Response.client_tag_matches ~etag:scoped_etag ~client_tag ->
      Http.Response.not_modified
        ~headers:(extra_headers @ validator @ [ Http_response_payload.vary_accept_encoding ]) reqd
  | Some _ | None ->
      let body, encoding = select_live_frame
        ~accept_encoding:(Httpun.Headers.get request.Httpun.Request.headers "accept-encoding")
        frame in
      Http.Response.bytes ~headers:(extra_headers @ validator @ encoding)
        ~content_type:Http.Response.json_content_type body reqd

let get_live = (fun state request reqd ->
    match live_workspace_precondition ~config:(Mcp_server.workspace_config state) (query_fields request) with
    | Error (status, detail) ->
        respond_json_value_with_cors ~status request reqd (error_json detail)
    | Ok fields ->
    match decode_live_query fields with
    | Error detail -> respond request reqd (Error (Lane_addon_operation.Request_rejected detail))
    | Ok (source, since) ->
        (match live_read ~config:(Mcp_server.workspace_config state) source ~since with
         | Ok (Live_no_screen json | Live_unchanged json) -> Http.Response.json_value ~compress:true ~request
             ~extra_headers:(Server_auth.admitted_cors_headers request) json reqd
         | Ok (Live_full { blob; blob_bytes; screen; fields; observation_seq; refreshing; mark = _;
                           picture = _; max_bytes = _; evidence = _ }) ->
             let key = (Workspace.masc_dir (Mcp_server.workspace_config state), source) in
             respond_live_frame request reqd
               (live_frame key ~blob ~blob_bytes ~screen ~fields ~observation_seq ~refreshing)
         | Ok Live_no_worker -> respond_json_value_with_cors ~status:`Service_unavailable request reqd
             (Server_refusal.json
                ~code:Server_refusal.Code.(Lane_addon Machine_observation_unavailable)
                no_worker_message)
         | Ok Live_superseded -> respond_json_value_with_cors ~status:`Service_unavailable request reqd
             (Server_refusal.json
                ~code:Server_refusal.Code.(Lane_addon Machine_observation_unavailable)
                superseded_message)
         | Error detail -> respond_json_value_with_cors ~status:`Service_unavailable request reqd
             (Server_refusal.json ~code:Server_refusal.Code.(Lane_addon Machine_observation_unavailable) detail)))

(* The current machine screen as its PNG file (#49804). The live answer and
   the machine stream carry the screen's size and reference; a view draws the
   pixels from here. The URL names the machine, not one frame, so a frame
   replaced between the JSON and this read is never an error: the view gets
   the newer picture. *)
let live_screen_path = "/api/v1/lane-addons/live/screen.png"
let png_content_type = "image/png"

let decode_live_screen_query fields =
  let* source, since = decode_live_query fields in
  match since with
  | None -> Ok source
  | Some _ -> Error "the screen route takes only source_kind"

let get_live_screen = (fun state request reqd ->
    let config = Mcp_server.workspace_config state in
    let refuse status detail =
      respond_json_value_with_cors ~status request reqd
        (Server_refusal.json
           ~code:Server_refusal.Code.(Lane_addon Machine_observation_unavailable) detail) in
    match live_workspace_precondition ~config (query_fields request) with
    | Error (status, detail) ->
        respond_json_value_with_cors ~status request reqd (error_json detail)
    | Ok fields ->
    match decode_live_screen_query fields with
    | Error detail -> respond request reqd (Error (Lane_addon_operation.Request_rejected detail))
    | Ok source ->
        (match live_read ~config source ~since:None with
         | Ok (Live_full { picture; max_bytes; _ }) ->
             (match Systhread_host.run ~label:"machine-live-screen-png" (fun () ->
                Lane_addon_sources.read_machine_screen
                  ~store:(Lane_addon_store.of_config config) ~max_bytes picture) with
              | Ok png ->
                  Http.Response.bytes
                    ~headers:(Server_auth.admitted_cors_headers request
                              @ [ "cache-control", "no-store"; "x-content-type-options", "nosniff" ])
                    ~content_type:png_content_type png reqd
              | Error detail -> refuse `Service_unavailable detail)
         (* Without [since] a loaded machine is always [Live_full]; the
            unchanged answer exists only for a caller that names a mark. *)
         | Ok (Live_no_screen _ | Live_unchanged _) ->
             refuse `Not_found "no machine program is loaded, so there is no screen"
         | Ok Live_no_worker -> refuse `Service_unavailable no_worker_message
         | Ok Live_superseded -> refuse `Service_unavailable superseded_message
         | Error detail -> refuse `Service_unavailable detail))

(* The sound one mark's moves made, as its WAV file (RFC "The DOS and MSX
   viewers play the sound each move made", 5.4). Unlike the screen, the URL
   names a mark: a newer clip would play now and again when its own event
   arrives, so a mark that is no longer current is a 409 and the view waits
   for that event. A mark observed again can name a shorter clip that ends
   at the same sample; the latest observation's clip is the one sent. *)
let live_sound_path = "/api/v1/lane-addons/live/sound.wav"
let wav_content_type = "audio/wav"

let decode_live_sound_query fields =
  let* () = known_query_fields ~route:"sound"
      ~known:["source_kind"; "incarnation"; "change_count"] fields in
  let* source = decode_live_source (List.assoc_opt "source_kind" fields) in
  match List.assoc_opt "incarnation" fields, List.assoc_opt "change_count" fields with
  | Some "", Some _ -> Error "incarnation must be non-empty"
  | Some incarnation, Some value ->
      let* count = decode_change_count ~name:"change_count" value in
      Ok (source, { count; incarnation })
  | Some _, None | None, Some _ | None, None ->
      Error "the sound route names its mark with incarnation and change_count"

let get_live_sound = (fun state request reqd ->
    let config = Mcp_server.workspace_config state in
    let refuse status code detail =
      respond_json_value_with_cors ~status request reqd
        (Server_refusal.json ~code:(Server_refusal.Code.Lane_addon code) detail) in
    let unavailable detail =
      refuse `Service_unavailable Server_refusal.Code.Machine_observation_unavailable detail in
    match decode_live_sound_query (query_fields request) with
    | Error detail -> respond request reqd (Error (Lane_addon_operation.Request_rejected detail))
    | Ok (source, wanted) ->
        (match live_read ~config source ~since:None with
         | Ok (Live_full { mark; fields; evidence; max_bytes; _ })
           when mark.count = wanted.count && String.equal mark.incarnation wanted.incarnation ->
             let sound = match List.assoc_opt "sound" fields with
               | Some json -> Machine_observation_packet.Sound_reference.of_json json
               | None -> Error "machine observation names no sound" in
             (match sound with
              | Error detail -> unavailable detail
              | Ok (Machine_observation_packet.Sound_reference.Off | Silent _) ->
                  refuse `Not_found Server_refusal.Code.Machine_sound_absent
                    "this mark made no sound to send"
              | Ok (Clip (range, wav)) ->
                  if not (List.mem { Lane_addon_types.uri = wav.uri; sha256 = Some wav.sha256 } evidence)
                  then unavailable "machine sound WAV is not declared as row evidence"
                  else
                    (match Systhread_host.run ~label:"machine-live-sound-wav" (fun () ->
                       Lane_addon_sources.read_machine_sound
                         ~store:(Lane_addon_store.of_config config) ~max_bytes range wav) with
                     | Ok bytes ->
                         Http.Response.bytes
                           ~headers:(Server_auth.admitted_cors_headers request
                                     @ [ "cache-control", "no-store"; "x-content-type-options", "nosniff" ])
                           ~content_type:wav_content_type bytes reqd
                     | Error detail -> unavailable detail))
         (* Without [since] a loaded machine is always [Live_full]. Another
            mark, or no machine at all, means the asked mark has passed. *)
         | Ok (Live_full _ | Live_no_screen _ | Live_unchanged _) ->
             refuse `Conflict Server_refusal.Code.Machine_mark_superseded
               "the machine has moved past this mark; its next event follows"
         (* A newer observation was published during the read. The asked
            mark is no longer the latest observation, as with another mark. *)
         | Ok Live_superseded ->
             refuse `Conflict Server_refusal.Code.Machine_mark_superseded superseded_message
         | Ok Live_no_worker -> unavailable no_worker_message
         | Error detail -> unavailable detail))

let post ~operation state caller request reqd =
    let access = source_access () in
    let keeper_caller = Server_auth_context.keeper_caller () in
    Http.Request.read_body_async reqd (fun body ->
        let result =
          let* args =
            Result.map_error (fun detail -> Lane_addon_operation.Request_rejected detail)
              (decode_body body)
          in
          dispatch ~caller ~access ~keeper_caller state operation args
        in
        respond request reqd result)

let respond_declaration request reqd = function
  | Ok json -> respond_json_value_with_cors request reqd json
  | Error (error : Lane_addon_declaration.error) ->
      let status = match error.code with
        | Invalid_request | Invalid_declaration -> `Bad_request
        | Not_found -> `Not_found | Revision_conflict -> `Conflict | Io_error -> `Internal_server_error in
      respond_json_value_with_cors ~status request reqd (Lane_addon_declaration.error_to_json error)

let read_declaration state _caller request reqd =
    let args = `Assoc (List.map (fun (key,value) -> key,`String value) (query_fields request)) in
    let access = source_access () in
    respond_declaration request reqd (Lane_addon_declaration_files.read_declaration ~access ~config:(Mcp_server.workspace_config state) args)

let save_declaration state _caller request reqd =
    let access = source_access () in
    Http.Request.read_body_async reqd (fun body ->
        let result = match decode_body body with
          | Error message -> Error {Lane_addon_declaration.code=Invalid_request;message;current=None}
          | Ok args -> Lane_addon_declaration_files.save_declaration ~access ~config:(Mcp_server.workspace_config state) args in
        respond_declaration request reqd result)

(* docs/guides/lane-declaration-editor.md: the declaration
   text with one binding.sources or binding.records entry put in, replaced or
   taken out. No file
   is read or written and no configuration lock is taken. The caller saves the
   answer through the declaration route above, which checks authority,
   validity and the revision as it does for any other text. *)
let edit_declaration _state _caller request reqd =
    Http.Request.read_body_async reqd (fun body ->
      let result =
        let* json = decode_body body
          |> Result.map_error (fun message -> Lane_addon_binding_edit.Invalid_request message) in
        let* (edit : Lane_addon_binding_edit.request) = Lane_addon_binding_edit.request_of_json json in
        (* Parsing and the line editor block, so they run off the Eio domain,
           as the loader's work does for a save. *)
        Systhread_host.run ~label:"lane-addon-declaration-edit" (fun () ->
          Lane_addon_binding_edit.edit edit.source_text edit.change) in
      match result with
      | Ok source_text ->
          respond_json_value_with_cors request reqd (`Assoc ["source_text", `String source_text])
      | Error refusal ->
          let status = match refusal with
            | Lane_addon_binding_edit.Invalid_request _ -> `Bad_request
            | Lane_addon_binding_edit.No_such_source _
            | Lane_addon_binding_edit.No_such_record _
            | Lane_addon_binding_edit.No_such_webhook _ -> `Not_found
            | Lane_addon_binding_edit.Source_exists _
            | Lane_addon_binding_edit.Record_exists _
            | Lane_addon_binding_edit.Webhook_exists _ -> `Conflict
            | Lane_addon_binding_edit.Uneditable_form _ -> `Code 422 in
          respond_json_value_with_cors ~status request reqd
            (`Assoc [ "error", `String (Lane_addon_binding_edit.refusal_message refusal);
                      "code", `String (Lane_addon_binding_edit.refusal_code refusal) ]))

type operator_request =
  | Describe_worker of { instance_id : string; expected_incarnation : string }
  | Invoke_worker of { instance_id : string; expected_incarnation : string; arguments : Yojson.Safe.t }
  | Invoke_installation of { installation_id : string; addon_id : string; arguments : Yojson.Safe.t }
let decode_operator_request body =
  let* json = decode_body body |> Result.map_error (fun _ -> ()) in
  match json with
  | `Assoc fields ->
      let names = List.map fst fields |> List.sort String.compare in
      let identity name = match List.assoc_opt name fields with
        | Some (`String value) when value <> "" && String.trim value = value -> Ok value
        | Some _ | None -> Error () in
      (match List.assoc_opt "mode" fields, List.assoc_opt "arguments" fields with
        | Some (`String "describe"), None
          when names = ["expected_incarnation";"instance_id";"mode"] ->
            let* instance_id = identity "instance_id" in
            let* expected_incarnation = identity "expected_incarnation" in
            Ok (Describe_worker {instance_id;expected_incarnation})
        | Some (`String "invoke"), Some (`Assoc _ as arguments)
          when names = ["arguments";"expected_incarnation";"instance_id";"mode"] ->
            let* instance_id = identity "instance_id" in
            let* expected_incarnation = identity "expected_incarnation" in
            Ok (Invoke_worker {instance_id;expected_incarnation;arguments})
        | Some (`String "invoke"), Some (`Assoc _ as arguments)
          when names = ["addon_id";"arguments";"installation_id";"mode"] ->
            let* installation_id = identity "installation_id" in
            let* addon_id = identity "addon_id" in
            Ok (Invoke_installation {installation_id;addon_id;arguments})
        | (Some _ | None), (Some _ | None) -> Error ())
  | _ -> Error ()

let private_headers = ["cache-control","no-store";"referrer-policy","no-referrer";
  "x-content-type-options","nosniff"]
let operator_callback _request reqd =
  (* Static page: no query/fragment is interpolated into server HTML or logs.
     Only its original same-origin opener can receive the private return. *)
  let script = {|const returned=window.location.href;
const originalOpener=window.opener;
const query=new URL(returned).searchParams;
const state=query.getAll("state").length===1?query.get("state"):null;
const receiptKind=query.get("error")==="access_denied"?"declined":"captured";
let connectionId=null;
let cleared=false;
const status=document.getElementById("status");
function deliver(){
  if(cleared || !originalOpener || originalOpener===window || state===null){
    status.textContent="The original connection window is unavailable. Keep this return open; its capture has not been confirmed.";
    return;
  }
  originalOpener.postMessage({kind:"masc-addon-oauth-callback",url:returned},window.location.origin);
  status.textContent="Waiting for the original connection to confirm capture. Keep this window open.";
}
window.addEventListener("message",event=>{
  if(cleared || state===null || event.source!==originalOpener || event.origin!==window.location.origin)return;
  const data=event.data;
  if(typeof data!=="object" || data===null || data.state!==state
    || typeof data.connection_id!=="string" || data.connection_id==="")return;
  if(data.kind==="masc-addon-oauth-pending"){
    if(connectionId===null)connectionId=data.connection_id;
    return;
  }
  if(data.kind!=="masc-addon-oauth-captured" || connectionId===null
    || data.connection_id!==connectionId || data.receipt_kind!==receiptKind)return;
  window.history.replaceState(null,"",window.location.pathname);
  cleared=true;
  originalOpener.postMessage({kind:"masc-addon-oauth-cleared",url:returned,connection_id:connectionId},window.location.origin);
  status.textContent="Return captured by the original connection. You can close this window.";
  window.close();
});
document.getElementById("retry").addEventListener("click",deliver);
deliver();
|} in
  let hash = Agent_core_sha256.digest_string script |> Agent_core_sha256.to_raw_string |> Base64.encode_string in
  let policy = "default-src 'none'; script-src 'sha256-" ^ hash ^ "'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" in
  Http.Response.html ~headers:(private_headers @ ["content-security-policy",policy;
    "cross-origin-opener-policy","same-origin-allow-popups"])
    ("<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><meta name=\"referrer\" content=\"no-referrer\"><title>Connection return</title>"
     ^ "<p id=\"status\">Returning to connection settings…</p><button id=\"retry\" type=\"button\">Retry original return</button><script>" ^ script ^ "</script></html>") reqd
let operator_control state _actor request reqd =
    let reply ?(status=`OK) value =
      Http.Response.with_scoped_headers private_headers (fun () ->
        Http.Response.json_value ~status ~compress:false ~request value reqd) in
    (* No reflected CORS and no dev-origin widening for private OAuth material.
       Native operator clients can omit Origin; browser clients must match. *)
    let origin = classify_request_origin
      ~request_authority:(Server_request_authority.current_exn ()) request in
    let allowed = match origin with
      | Single_origin {admission=Same_origin;_} -> true
      | Missing_origin ->
          (match Httpun.Headers.get_multi request.Httpun.Request.headers "sec-fetch-site" with
           | [] -> true | [_] | _::_::_ -> false)
      | Single_origin {admission=(Allowed_dev_origin|Rejected);_}
      | Multiple_origins | Malformed_origin -> false in
    let config = Mcp_server.workspace_config state in
    match allowed, request_credential_standing () with
    | false, _ -> reply ~status:`Forbidden (error_json "private operator origin refused")
    | true, (Agent_credential | Player_credential | No_credential) ->
        reply ~status:`Forbidden (error_json "operator credential required")
    | true, Operator_credential ->
        Http.Request.read_body_async_with_limit reqd ~max_bytes:(Http.Request.max_body_bytes ())
          ~on_error:(function
            | Http.Request.Too_large _ -> reply ~status:`Payload_too_large (error_json "private operator request too large")
            | Http.Request.Internal _ -> reply ~status:`Internal_server_error (error_json "private operator operation unavailable"))
          ~on_body:(fun body ->
          match decode_operator_request body with
          | Error () -> reply ~status:`Bad_request (error_json "invalid private operator request")
          | Ok asked ->
              let access = Lane_addon_sources.Operator_configuration in
              let result = match asked with
                | Describe_worker {instance_id;expected_incarnation} -> Lane_addon_tool_call.operator_schema ~config ~access ~instance_id ~expected_incarnation
                    |> Result.map (fun schema -> `Assoc [
                         "schema", Option.value schema ~default:`Null;
                         "operator_observation_effects", `Bool true])
                | Invoke_worker {instance_id;expected_incarnation;arguments} -> Lane_addon_tool_call.call_operator ~config ~access ~instance_id ~expected_incarnation ~arguments
                | Invoke_installation {installation_id;addon_id;arguments} -> Lane_addon_tool_call.call_installation ~config ~access ~installation_id ~addon_id ~arguments in
              match result with
              | Ok value -> reply value
              | Error Lane_addon_instance.Operator_unavailable -> reply ~status:`Conflict (error_json "original operator control unavailable")
              | Error Lane_addon_instance.Operator_rejected -> reply ~status:`Bad_request (error_json "operator request refused")
              | Error Lane_addon_instance.Operator_outcome_unknown -> reply ~status:`Conflict (error_json "operator outcome unknown; inspect before another attempt"))

(* RFC operator-quiz §4.6: an installation's questions, beside the Keeper
   questions in Approvals. Questions and resolutions use the Keeper wire form,
   so one editor answers both. *)
type asks_query =
  | Questions of { include_resolved : bool }
  | Study of { declaration_id : string; ask_id : string option }

let decode_asks_query fields =
  let valid id = String.is_valid_utf_8 id && not (String_util.is_blank id) in
  match fields with
  | [] | ["include_resolved", "false"] -> Ok (Questions { include_resolved = false })
  | ["include_resolved", "true"] -> Ok (Questions { include_resolved = true })
  | ["declaration_id", declaration_id] when valid declaration_id ->
    Ok (Study { declaration_id; ask_id = None })
  | ["declaration_id", declaration_id; "ask_id", id]
  | ["ask_id", id; "declaration_id", declaration_id] when valid declaration_id && valid id ->
    Ok (Study { declaration_id; ask_id = Some id })
  | _ -> Error "asks accepts optional include_resolved=true|false, or a non-blank declaration_id with an optional non-blank ask_id"

let asked_for_json : Lane_addon_asks.asked_for option -> Yojson.Safe.t = function
  | None -> `Null
  | Some { keeper; called } ->
    `Assoc
      ([ "name", `String (Keeper_id.Keeper_name.to_string keeper); "called", `Bool called ]
       @ (if called then [] else [ "detail", `String Lane_addon_asks.not_called ]))

let study_json (instance_id, lanes) =
  `Assoc (("instance_id", `String instance_id) :: Lane_addon_presentation.study_fields lanes)

let installation_ask_json ?target ~declaration_id (ask_id, ((ask : Lane_addon_asks.ask), resolution)) =
  `Assoc
    ([ "declaration_id", `String declaration_id
    ; "title", `String ask.title
    ; "ask_id", `String ask_id
    ; "asked_at", `Float ask.asked_at
    ; "context", (match ask.context with None -> `Null | Some text -> `String text)
    ; "keeper", asked_for_json ask.asked_for
    ; "questions", `List (List.map Keeper_ask_operator_projection.ask_question_json ask.questions)
    ; "resolution", Keeper_ask_operator_projection.ask_resolution_json resolution ]
     @ Shared_types.Study_notes.fields ask.study_notes
     @ match target with
       | None -> []
       | Some (Lane_addon_host_cycle.Study address) -> ["study", study_json address]
       | Some Study_waiting -> ["study", `Assoc ["state", `String "waiting_for_worker"]]
       | Some Study_disabled -> ["study", `Assoc ["state", `String "disabled"]]
       | Some (Package {addon_id; answer_instance_id}) ->
           ("addon_id", `String addon_id) ::
           (match answer_instance_id with
            | None -> []
            | Some id -> ["answer_instance_id", `String id]))

let asks_payload ~config ~reader ~include_resolved =
  let* questions = Lane_addon_host_cycle.installation_questions ~config ~reader in
  Ok (`Assoc ["asks", `List (List.concat_map (fun {Lane_addon_host_cycle.declaration_id; rows; target} ->
    rows
    |> List.filter (fun (_, (_, resolution)) ->
         include_resolved || Keeper_ask_operator_projection.ask_row_is_open resolution)
    |> List.map (installation_ask_json ?target ~declaration_id)) questions)])

let study_payload ~config ~access ~declaration_id ~ask_id =
  let* status = Lane_addon_host_cycle.installation_study ~config ~access ~declaration_id ~ask_id
    |> Result.map_error (fun _ -> "the installation question status is unavailable") in
  let state value = `Assoc ["state", `String value] in
  let study, resolution = match status with
    | Lane_addon_host_cycle.Installation study -> study, `Null
    | Missing_question -> None, `Null
    | Open_question -> None, state "open"
    | Withdrawn_question -> None, state "withdrawn"
    | Answered_question study -> study, state "answered" in
  Ok (`Assoc ["declaration_id", `String declaration_id; "ask_id", Json_encode.string_opt ask_id;
              "study", Option.fold ~none:`Null ~some:study_json study; "resolution", resolution])

let handle_asks state request reqd =
  let config = Mcp_server.workspace_config state in
  let (_ : string option), access = read_context request in
  match live_workspace_precondition ~config (query_fields request) with
  | Error (status, detail) -> respond_json_value_with_cors ~status request reqd (error_json detail)
  | Ok fields ->
    match decode_asks_query fields with
    | Error detail -> respond request reqd (Error (Lane_addon_operation.Request_rejected detail))
    | Ok query ->
      let reply = function
        | Ok json -> respond_json_value_with_cors request reqd json
        | Error detail ->
          respond_json_value_with_cors ~status:`Internal_server_error request reqd (error_json detail) in
      match query, access with
      | Questions { include_resolved }, _ ->
          let reader = { Lane_addon_visibility.access; keeper_caller = Server_auth_context.keeper_caller () } in
          reply (asks_payload ~config ~reader ~include_resolved)
      | Study { declaration_id; ask_id }, Lane_addon_sources.Operator_configuration ->
          reply (study_payload ~config ~access ~declaration_id ~ask_id)
      | Study _, (Keeper _ | Unauthenticated) ->
          respond_json_value_with_cors ~status:`Forbidden request reqd (error_json "operator credential required")

let decode_ask_answer body =
  let* json = decode_body body in
  match json with
  | `Assoc fields ->
    let known = ["declaration_id"; "ask_id"; "answers"; "session_id"] in
    let* () = match List.find_opt (fun (name, _) -> not (List.mem name known)) fields with
      | None -> Ok ()
      | Some (name, _) -> Error ("unknown ask-answer field: " ^ name) in
    let nonblank name = match List.assoc_opt name fields with
      | Some (`String value) when String.trim value <> "" -> Ok value
      | Some _ | None -> Error (name ^ " must be a non-blank string") in
    let* declaration_id = nonblank "declaration_id" in
    let* ask_id = nonblank "ask_id" in
    let* submissions = match List.assoc_opt "answers" fields with
      | Some answers -> Keeper_ask.submissions_of_json answers
      | None -> Error "answers is required" in
    let* session_id = match List.assoc_opt "session_id" fields with
      | None -> Ok None
      | Some (`String value) when String.trim value <> "" -> Ok (Some value)
      | Some _ -> Error "session_id must be a non-blank string" in
    Ok (declaration_id, ask_id, submissions, session_id)
  | _ -> Error "request body must be a JSON object"

let ask_answer_failure_response ~ask_id (failure : Lane_addon_asks.answer_failure) =
  let detail = Lane_addon_asks.answer_failure_to_string failure in
  match failure with
  | Ask_not_found -> `Not_found, error_json detail
  | Already_answered { answered_at } ->
    `Conflict, `Assoc [ "error", `String detail; "state", `String "answered"
                      ; "ask_id", `String ask_id; "answered_at", `Float answered_at ]
  | Already_withdrawn { withdrawn_at } ->
    `Conflict, `Assoc [ "error", `String detail; "state", `String "withdrawn"
                      ; "ask_id", `String ask_id; "withdrawn_at", `Float withdrawn_at ]
  | Rejected invalid ->
    `Bad_request, `Assoc [ "error", `String detail
                         ; "invalid_answers", `List (List.map (fun reason ->
                             `String (Keeper_ask.invalid_answer_to_string reason)) invalid) ]
  | Store_failed _ -> `Internal_server_error, error_json detail

let told_json = function
  | None -> `Null
  | Some (keeper, told) ->
    `Assoc
      (("keeper", `String (Keeper_id.Keeper_name.to_string keeper))
       :: (match told with
           | Ok () -> [ "delivered", `Bool true ]
           | Error detail -> [ "delivered", `Bool false; "detail", `String detail ]))

let ask_answer_recorded_json ~declaration_id ~ask_id ~answer_count ~told =
  `Assoc [ "recorded", `Bool true; "declaration_id", `String declaration_id
         ; "ask_id", `String ask_id; "answer_count", `Int answer_count; "told", told_json told ]

let handle_ask_answer ~principal ~pat_binding state request reqd =
  let caller = Server_auth_context.keeper_caller () in
  Http.Request.read_body_async reqd (fun body ->
    match decode_ask_answer body with
    | Error detail -> respond request reqd (Error (Lane_addon_operation.Request_rejected detail))
    | Ok (declaration_id, ask_id, submissions, session_id) ->
      let responder =
        { Keeper_ask.surface = Surface_ref.Dashboard { session_id }
        ; actor_id = Some (Auth_gate.actor_of_principal principal); display_name = None } in
      (* Protected: the Keeper is told also when the person leaves the page at
         once. A recorded answer takes no second one, so nothing else would. *)
      match Eio.Cancel.protect (fun () ->
          let* ask, answers =
            Lane_addon_host_cycle.answer_installation_question ~config:(Mcp_server.workspace_config state)
              ~declaration_id ~ask_id ~submissions ~responder in
          Ok (answers, Server_lane_addon_ask_keeper.tell ~state ~caller ~principal ~pat_binding ask answers)) with
      | Ok (answers, told) ->
        respond_json_value_with_cors request reqd
          (ask_answer_recorded_json ~declaration_id ~ask_id ~answer_count:(List.length answers) ~told)
      | Error failure ->
        let status, json = ask_answer_failure_response ~ask_id failure in
        respond_json_value_with_cors ~status request reqd json)

let register_delivery ~sw ~clock =
  Lane_addon_runtime.register_delivery_handler (fun ~config ~caller ~keeper_caller ~keeper_name ~prompt ->
    let keeper_name_str = Keeper_id.Keeper_name.to_string keeper_name in
    match
      Keeper_access.judge_named_keeper
        ~caller:keeper_caller
        ~scope:Keeper_access_scope.Private_mutate
        ~allow_unregistered_for_admin:false
        ~keeper:keeper_name_str
    with
    | Error refusal -> Error (Keeper_access.refusal_to_string refusal)
    | Ok () ->
      (match current_server_state () with
       | None -> Error "server state is unavailable for Keeper evidence delivery"
       | Some state ->
         let current_config = Mcp_server.workspace_config state in
         if not (String.equal config.Workspace.base_path current_config.Workspace.base_path)
         then Error "evidence belongs to a different workspace"
         else
           let context : _ Keeper_tool_surface.context = {
             config; agent_name = caller; sw; clock;
             proc_mgr = state.Mcp_server.proc_mgr; net = state.Mcp_server.net;
             publication_recovery_provider = Mcp_server.publication_recovery_availability_provider state;
           } in
           let* message = Keeper_invocation_contract.direct_message
             ~media_store:(Tool_blob_media_store.of_base_path ~base_path:config.Workspace.base_path)
             ~keeper_name:keeper_name_str ~prompt ~direct_reply:true
             ~surface_context:(`Assoc ["kind", `String "lane_addon_evidence"; "optional", `Bool true])
             ~channel:"" ~user_blocks:[] ~attachments:[] ()
             |> Result.map_error Keeper_invocation_contract.request_error_to_string in
           let result = Keeper_tool_surface.dispatch_keeper_msg ~submitted_by:caller context ~message in
           match result with
           | Tool_result.Completed _ | Tool_result.Deferred _ -> Ok (Tool_result.to_json result)
           | Tool_result.Failed failure -> Error failure.message))

let register_graphql_image_inspector ~clock =
  Graphql_runtime_tools_usage.install_lane_addon_exported_tools_reader
    (fun config ->
      let workers = Lane_addon_exports.exported_tool_names ~config in
      workers @ Machine_tools.names_reaching workers);
  Graphql_lane_addons.install_image_inspector (fun package ->
      match current_server_state () with
      | None ->
          Graphql_lane_addons.Image_unverified
            { detail =
                "Server process manager unavailable; image inspection was not performed"
            ; timed_out = false
            }
      | Some state -> (
          match state.Mcp_server.proc_mgr with
          | None ->
              Graphql_lane_addons.Image_unverified
                { detail =
                    "Server process manager unavailable; image inspection was not performed"
                ; timed_out = false
                }
          | Some mgr -> (
              let control_timeout_sec =
                Env_config_runtime.Lane_addon_control.command_timeout_sec ()
              in
              match
                Lane_addon_worker.inspect_image ~clock ~control_timeout_sec ~mgr
                  ~package ()
              with
              | Ok image ->
                  Graphql_lane_addons.Image_available
                    { digest = Lane_addon_engine.image_digest image }
              | Error error ->
                  Graphql_lane_addons.Image_unverified
                    { detail = Lane_addon_worker.error_to_string error
                    ; timed_out = engine_silent error
                    })))

let add_routes ~sw ~clock router =
  register_delivery ~sw ~clock;
  register_graphql_image_inspector ~clock;
  Graphql_lane_addons.install_confidential_component
    Server_routes_http_routes_workspace.component_is_confidential;
  router
  |> Server_route.get Server_route.Read_auth "/api/v1/lane-addons/package-catalog" get_package_catalog
  |> Server_route.get Server_route.Read_auth "/api/v1/lane-addons/package-preview" get_package_preview
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_lane_updates" }) "/api/v1/lane-addons/subscriptions"
       (fun state caller request reqd ->
         let access = source_access () in
         let keeper_caller = Server_auth_context.keeper_caller () in
         Http.Request.read_body_async reqd (fun body ->
             let result =
               let* args =
                 decode_body body
                 |> Result.map_error (fun detail ->
                   Lane_addon_subscription.Request_rejected detail)
               in
               Lane_addon_subscription.handle ~access ~keeper_caller ~config:(Mcp_server.workspace_config state) ~caller args
             in
             respond request reqd
               (Result.map_error
                  (function
                    | Lane_addon_subscription.Policy_rejected detail ->
                      Lane_addon_operation.Policy_rejected detail
                    | Lane_addon_subscription.Authorization_unread detail ->
                      Lane_addon_operation.Authorization_unread detail
                    | Lane_addon_subscription.Request_rejected detail ->
                      Lane_addon_operation.Request_rejected detail)
                  result)))
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/lane-addons/declaration" read_declaration
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/lane-addons/declaration" save_declaration
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/lane-addons/declaration/edit" edit_declaration
  |> Server_route.post (Server_route.Private_token_permission Masc_domain.CanAdmin) "/api/v1/lane-addons/operator" operator_control
  |> Server_route.get (Server_route.Self_authenticated Route_access.External_oauth_callback) "/addons/oauth/callback" operator_callback
  |> Server_route.get Server_route.Read_auth "/api/v1/lane-addons" get_inspect
  |> Server_route.get Server_route.Read_auth "/api/v1/lane-addons/impact" get_impact
  |> Server_route.get Server_route.Read_auth "/api/v1/lane-addons/slice" get_slice
  |> Server_route.get Server_route.Read_auth "/api/v1/lane-addons/actions" get_action
  |> Server_route.get (Server_route.Permission Masc_domain.CanPlayMachine) "/api/v1/lane-addons/live" get_live
  |> Server_route.get (Server_route.Permission Masc_domain.CanPlayMachine) live_screen_path get_live_screen
  |> Server_route.get (Server_route.Permission Masc_domain.CanPlayMachine) live_sound_path get_live_sound
  |> Server_route.get Server_route.Read_auth "/api/v1/lane-addons/asks" handle_asks
  |> Server_route.post (Server_route.Tool_principal { tool_name = "lane_addon_ask_answer_route" }) "/api/v1/lane-addons/ask-answer"
       (fun state principal pat_binding request reqd ->
         handle_ask_answer ~principal ~pat_binding state request reqd)
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_lane_act" }) "/api/v1/lane-addons/actions" (post ~operation:Lane_addon_operation.Act)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/lane-addons/attach" (post ~operation:Lane_addon_operation.Attach)
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_lane_observe" }) "/api/v1/lane-addons/observe" (post ~operation:Lane_addon_operation.Observe)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/lane-addons/detach" (post ~operation:Lane_addon_operation.Detach)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/lane-addons/restart" (post ~operation:Lane_addon_operation.Restart)
  |> Server_route.post (Server_route.Tool_actor { tool_name = "lane_addon_retain_route" }) "/api/v1/lane-addons/retain" (post ~operation:Lane_addon_operation.Retain)
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_lane_evidence" }) "/api/v1/lane-addons/evidence" (post ~operation:Lane_addon_operation.Evidence)
