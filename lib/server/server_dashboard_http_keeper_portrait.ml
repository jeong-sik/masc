module Http = Http_server_eio
module Look = Keeper_portrait_look
module Draw = Keeper_portrait_draw
module Style = Keeper_portrait_style
module Scene = Keeper_portrait_scene

let prefix = Server_dashboard_http_keeper_api_types.keeper_api_prefix
let file_name = "portrait.png"

(* A request without [size] gets a picture big enough to scale down cleanly
   into any avatar the dashboard draws, and still quick to draw. *)
let default_size = 160

(* Avatars are auth-gated per session ([Vary: Cookie, Authorization]). Allow a
   bounded browser reuse window with background revalidation so reloads and new
   tabs do not block on dozens of portrait revalidations across a high-RTT link,
   while keeping equipment/binary staleness tightly bounded. Requests that bind
   [expected_equipment] still send [no-cache] so equipment-drift 409 responses
   always revalidate. *)
let cache_control = "private, max-age=60, stale-while-revalidate=300"
let equipment_bound_cache_control = "private, no-cache"
let credential_vary_headers = [ "vary", "Cookie, Authorization" ]

(* A budget in bytes rather than a count of entries, because one 512 px
   portrait weighs as much as dozens of the 64 px ones the dashboard asks
   for. Eight MiB holds a handful of the largest and every Keeper at the
   dashboard's size many times over. *)
let cache_byte_budget = 8 * 1024 * 1024

let route path =
  if not (String.starts_with ~prefix path) then None
  else
    let rest = String.sub path (String.length prefix) (String.length path - String.length prefix) in
    match String.split_on_char '/' rest with
    | [ name; file ] when name <> "" && String.equal file file_name -> Some name
    | _ -> None

type build =
  | Executable of string
  | Unscoped

(* [Build_identity] hashes the executable once per process and keeps the
   digest; the server asks for it at start-up. *)
let current_build () =
  match (Build_identity.current ()).executable_sha256 with
  | Some digest -> Executable digest
  | None -> Unscoped

type framing = Portrait of Draw.size | Landscape of Scene.t * Scene.size

module Cache = struct
  type key = string * framing * Style.t * string

  type t =
    { byte_budget : int
    ; table : (key, string) Hashtbl.t
    ; order : key Queue.t  (* insertion order, oldest first *)
    ; mutable bytes : int
    ; lock : Mutex.t  (* no I/O or yield inside; requests may run on any domain *)
    }

  let create ~byte_budget =
    { byte_budget; table = Hashtbl.create 64; order = Queue.create (); bytes = 0; lock = Mutex.create () }

  let length t = Mutex.protect t.lock (fun () -> Hashtbl.length t.table)
  let bytes t = Mutex.protect t.lock (fun () -> t.bytes)
  let find t key = Mutex.protect t.lock (fun () -> Hashtbl.find_opt t.table key)

  let rec evict_until_within t =
    if t.bytes > t.byte_budget then
      match Queue.take_opt t.order with
      | None -> ()
      | Some key ->
        (match Hashtbl.find_opt t.table key with
         | Some png ->
           Hashtbl.remove t.table key;
           t.bytes <- t.bytes - String.length png
         | None -> ());
        evict_until_within t

  (* A picture larger than the whole budget is served but not kept. Two
     requests that drew the same picture at once store it once. *)
  let add t key png =
    if String.length png <= t.byte_budget then
      Mutex.protect t.lock (fun () ->
        if not (Hashtbl.mem t.table key) then begin
          Hashtbl.replace t.table key png;
          Queue.push key t.order;
          t.bytes <- t.bytes + String.length png;
          evict_until_within t
        end)
end

let process_cache = Cache.create ~byte_budget:cache_byte_budget

type answer =
  | Invalid_name
  | Invalid_size of string
  | Invalid_scene of string
  | Invalid_scene_width of string
  | Invalid_style of string
  | Invalid_preview of string
  | Invalid_equipment of string
  | Equipment_changed
  | Unknown_keeper
  | Lookup_failed of string
  | Encode_failed of string
  | Not_modified of string
  | Png of { etag : string; png : string }

(* The HTTP parameter is a decimal width. Each renderer checks its own range. *)
let requested_width ~default ~maximum = function
  | None -> Some default
  | Some raw when String.length raw > 0
               && String.length raw <= String.length (string_of_int maximum)
               && String.for_all (fun c -> c >= '0' && c <= '9') raw ->
    int_of_string_opt raw
  | Some _ -> None

let framing_of_request ~scene ~size =
  let raw = Option.value size ~default:"" in
  match scene with
  | None ->
    Option.bind (requested_width ~default:default_size ~maximum:Draw.max_size size) Draw.size_of_int
    |> Option.map (fun edge -> Portrait edge)
    |> Option.to_result ~none:(Invalid_size raw)
  | Some id ->
    match Scene.of_string id with
    | None -> Error (Invalid_scene id)
    | Some scene ->
      Option.bind (requested_width ~default:Scene.max_width ~maximum:Scene.max_width size) Scene.size_of_width
      |> Option.map (fun width -> Landscape (scene, width))
      |> Option.to_result ~none:(Invalid_scene_width raw)

let draw ~style ~name ~equipment framing =
  match framing with
  | Portrait size ->
    let image = Draw.render ~style (Look.body_of_name name) equipment size in
    Rgb_png.encode_rgba ~width:image.edge ~height:image.edge ~rgba:image.rgba
  | Landscape (scene, width) ->
    let image = Scene.render scene ~style ~name equipment width in
    Rgb_png.encode_rgba ~width:image.width ~height:image.height ~rgba:image.rgba

let png_of cache ~name ~style ~equipment framing =
  let key = name, framing, style, Keeper_portrait_equipment.key equipment in
  match Cache.find cache key with
  | Some png -> Ok png
  | None ->
    match Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () -> draw ~style ~name ~equipment framing) with
    | Ok png -> Cache.add cache key png; Ok png
    | Error _ as refused -> refused

let build_tag digest ~name ~style ~equipment framing =
  let layout, width = match framing with
    | Portrait edge -> "portrait", Draw.int_of_size edge
    | Landscape (scene, size) -> Scene.to_string scene, Scene.width_of_size size in
  Http.Response.etag_of_body
    (String.concat "\000" [ digest; name; layout; Style.to_string style;
       string_of_int width; Keeper_portrait_equipment.key equipment ])

let answer ~cache ~build ~name ~size ~scene ~style ~preview ~expected_equipment ~keeper_present ~equipment ~holds_tag =
  if not (Keeper_config.validate_name name) then Invalid_name
  else
    match framing_of_request ~scene ~size with
    | Error refusal -> refusal
    | Ok framing ->
      let style = match style with
        | None -> Ok (Style.of_name name)
        | Some raw -> Option.to_result ~none:raw (Style.of_string raw) in
      match style with
      | Error raw -> Invalid_style raw
      | Ok style ->
      let preview = match preview with
        | None -> Ok None
        | Some id -> Option.to_result ~none:id
            (Option.map Option.some (Keeper_portrait_item.of_id id)) in
      match preview with
      | Error id -> Invalid_preview id
      | Ok preview ->
      match expected_equipment with
      | Some (Error detail) -> Invalid_equipment detail
      | Some (Ok _) | None ->
      match keeper_present () with
      | Error message -> Lookup_failed message
      | Ok false -> Unknown_keeper
      | Ok true ->
        match equipment () with
        | Error message -> Lookup_failed message
        | Ok equipment when (match expected_equipment with
            | Some (Ok expected) -> expected <> equipment
            | Some (Error _) | None -> false) -> Equipment_changed
        | Ok equipment ->
        let equipment = match preview with
          | None -> equipment
          | Some item -> Keeper_portrait_item.preview item equipment in
        match build with
        | Executable digest ->
          let etag = build_tag digest ~name ~style ~equipment framing in
          if holds_tag etag then Not_modified etag
          else (
            match png_of cache ~name ~style ~equipment framing with
            | Ok png -> Png { etag; png }
            | Error message -> Encode_failed message)
        | Unscoped ->
          match png_of cache ~name ~style ~equipment framing with
          | Error message -> Encode_failed message
          | Ok png ->
            let etag = Http.Response.etag_of_body png in
            if holds_tag etag then Not_modified etag else Png { etag; png }

(* [lstat], not a read: a public GET must not decode, repair, rewrite or
   count failures on the Keeper's metadata. The path is built here rather than
   by [Keeper_types_profile.keeper_meta_path], which creates the Keeper
   directory when it is missing. *)
let keeper_present config name () =
  let path =
    Filename.concat
      (Workspace.keepers_runtime_dir config)
      (Keeper_runtime_root_entry.keeper_basename ~keeper_name:name Keeper_runtime_root_entry.Metadata)
  in
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_REG; _ } -> Ok true
  | { Unix.st_kind = (Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK); _ } ->
    Error (Printf.sprintf "keeper metadata %s is not a regular file" path)
  (* A name too long for the file system cannot belong to a Keeper either. *)
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR | Unix.ENAMETOOLONG), _, _) -> Ok false
  | exception Unix.Unix_error (error, _, _) ->
    Error (Printf.sprintf "keeper metadata %s: %s" path (Unix.error_message error))

let error_json message = `Assoc [ "error", `String message ]

let handle_get state request reqd name =
  let config = Mcp_server.workspace_config state in
  let refuse status message =
    Server_auth.respond_json_value_with_cors ~status request reqd (error_json message)
  in
  let expected_equipment = Server_utils.query_param request "expected_equipment"
    |> Option.map (fun raw ->
      match Yojson.Safe.from_string raw with
      | json -> Keeper_portrait_equipment.of_json json
      | exception Yojson.Json_error detail -> Error detail) in
  match
    answer ~expected_equipment ~cache:process_cache ~build:(current_build ()) ~name
      ~size:(Server_utils.query_param request "size")
      ~scene:(Server_utils.query_param request "scene")
      ~preview:(Server_utils.query_param request "preview")
      ~style:(Server_utils.query_param request "style")
      ~keeper_present:(keeper_present config name)
      ~equipment:(fun () -> Candle_equipment.read_persisted ~now:Time_compat.now ~base_path:config.Workspace.base_path ~keeper:name)
      ~holds_tag:(fun etag -> Http.Response.request_holds_tag ~etag request)
  with
  | Invalid_name -> refuse `Bad_request (Printf.sprintf "invalid keeper name: %s" name)
  | Invalid_size raw ->
    refuse `Bad_request
      (Printf.sprintf "size must be a whole number of pixels from %d to %d, not %S"
         Draw.min_size Draw.max_size raw)
  | Invalid_scene raw -> refuse `Bad_request (Printf.sprintf "unknown Keeper scene: %S" raw)
  | Invalid_scene_width raw -> refuse `Bad_request
      (Printf.sprintf "scene width must be a whole number of pixels from %d to %d, got %S"
         Scene.min_width Scene.max_width raw)
  | Invalid_equipment detail -> refuse `Bad_request ("invalid expected equipment: " ^ detail)
  | Equipment_changed -> refuse `Conflict "Keeper equipment changed; refresh the Keeper observation before reading its portrait"
  | Unknown_keeper -> refuse `Not_found (Printf.sprintf "keeper %S not found" name)
  | Invalid_style raw -> refuse `Bad_request (Printf.sprintf "unknown portrait style: %S" raw)
  | Invalid_preview id -> refuse `Bad_request (Printf.sprintf "unknown portrait item: %s" id)
  | Lookup_failed message -> refuse `Service_unavailable message
  | Encode_failed message -> refuse `Internal_server_error message
  | Not_modified etag ->
    let cc =
      match expected_equipment with
      | Some _ -> equipment_bound_cache_control
      | None -> cache_control
    in
    Http.Response.bytes_not_modified ~extra_headers:credential_vary_headers ~etag ~cache_control:cc reqd
  | Png { etag; png } ->
    let cc =
      match expected_equipment with
      | Some _ -> equipment_bound_cache_control
      | None -> cache_control
    in
    Http.Response.bytes_cached ~extra_headers:credential_vary_headers ~etag ~cache_control:cc ~request ~content_type:"image/png" png reqd
