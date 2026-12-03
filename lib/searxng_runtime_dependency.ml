module Prerequisites = Sandbox_prerequisites

type endpoint = Answers | Refuses_json | Unreachable

type probe = { url : string; endpoint : endpoint }

type check = {
  docker : bool;
  container : Prerequisites.searxng_container;
  probe : probe option;
}

(* A health probe, not a search worth reading: the query only has to be one a
   search accepts. *)
let probe_query = "masc"
let probe_timeout_sec = 5
let probe_max_response_bytes = 262144

(* The same bound [Sandbox_readiness] puts on its own [docker info]: a Docker
   that is wedged answers late or never, and a catalog print asks it up to four
   times. *)
let capture argv =
  let timeout_sec =
    Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Env_config_sandbox.Shell_timeout.Read ()
  in
  match Process_eio.run_argv_with_status_split_or_refusal ~timeout_sec argv with
  | Ok (Unix.WEXITED 0, stdout, _) -> Ok stdout
  | Ok ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _, _) | Error _ -> Error ()

let get url =
  Tool_local_runtime_http.http_get_text_with_status
    ~timeout_sec:probe_timeout_sec
    ~max_response_bytes:probe_max_response_bytes
    url

let docker_up ~run =
  match run [ "docker"; "info"; "--format"; "{{.ServerVersion}}" ] with
  | Ok _ -> true
  | Error () -> false

let ( let* ) = Result.bind

let parse_binding : Yojson.Safe.t -> (Prerequisites.searxng_binding, unit) result =
  function
  | `Assoc fields ->
    (match List.assoc_opt "HostIp" fields, List.assoc_opt "HostPort" fields with
     | Some (`String host), Some (`String port) ->
       let* host_ip =
         if String.equal host "" then Ok None
         else Ipaddr.of_string host |> Result.map Option.some |> Result.map_error (fun _ -> ())
       in
       let* host_port = match port with
         | "" | "0" -> Ok None
         | text ->
           (match int_of_string_opt text with
            | Some port when port > 0 && port <= 65535 -> Ok (Some port)
            | Some _ | None -> Error ()) in
       Ok { Prerequisites.host_ip; host_port }
     | _ -> Error ())
  | _ -> Error ()

let parse_bindings fields key =
  let rec parse acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest ->
      let* binding = parse_binding item in
      parse (binding :: acc) rest
  in
  match List.assoc_opt key fields with
  | Some `Null -> Ok []
  | Some (`List items) -> parse [] items
  | _ -> Error ()

let is_container_id id =
  String.length id = 64
  && String.for_all (function '0'..'9' | 'a'..'f' -> true | _ -> false) id

let container_of_inspection output =
  (* These are Docker API status words. A stopped container has only its
     creation-time mapping. For a running one use the actual published port,
     including ports Docker chose dynamically. *)
  match Yojson.Safe.from_string output with
  | `Assoc fields ->
    (match List.assoc_opt "status" fields with
     | Some (`String "running") -> Prerequisites.Searxng_running (parse_bindings fields "published")
     | Some (`String ("created" | "exited")) ->
       (match List.assoc_opt "id" fields with
        | Some (`String container_id) when is_container_id container_id ->
          Prerequisites.Searxng_stopped { container_id; bindings = parse_bindings fields "configured" }
        | _ -> Prerequisites.Searxng_unusable "Docker inspection returned an invalid container ID")
     | Some (`String "paused") -> Prerequisites.Searxng_paused
     | Some (`String "restarting") -> Prerequisites.Searxng_restarting
     | Some (`String status) when status <> "" -> Prerequisites.Searxng_unusable status
     | _ -> Prerequisites.Searxng_unusable "Docker inspection returned no container status")
  | _ | (exception Yojson.Json_error _) ->
    Prerequisites.Searxng_unusable "Docker inspection was unreadable"

let inspect_format =
  let port = Printf.sprintf "%d/tcp" Prerequisites.searxng_container_port in
  Printf.sprintf
    {|{"id":{{json .Id}},"status":{{json .State.Status}},"configured":{{with .HostConfig.PortBindings}}{{json (index . %S)}}{{else}}null{{end}},"published":{{with .NetworkSettings.Ports}}{{json (index . %S)}}{{else}}null{{end}}}|}
    port port

let container_state ~run =
  match
    run
      [ "docker"; "inspect"; "--type"; "container"; "--format"; inspect_format
      ; Prerequisites.searxng_container_name ]
  with
  | Ok output -> container_of_inspection output
  | Error () -> Prerequisites.Searxng_absent

(* Docker is asked about the container only when it answers at all. *)
let look_at_docker ~run =
  let docker = docker_up ~run in
  docker, (if docker then container_state ~run else Prerequisites.Searxng_absent)

let container ?(run = capture) () = snd (look_at_docker ~run)

let endpoint_of ~get ~classify_json url =
  let search =
    Printf.sprintf "%s/search?q=%s&format=json" url (Uri.pct_encode probe_query)
  in
  match get search with
  | Ok (Some 200, body) -> Ok (classify_json body)
  | Ok (Some 403, _) -> Error Refuses_json
  | Ok _ | Error _ -> Error Unreachable

let service_readiness_json body =
  match Yojson.Safe.from_string body with
  | `Assoc fields
    when List.mem_assoc "results" fields
         && List.mem_assoc "query" fields
         && List.mem_assoc "unresponsive_engines" fields -> Answers
  | _ | (exception Yojson.Json_error _) -> Refuses_json

let probe ~get url =
  let endpoint =
    match endpoint_of ~get ~classify_json:service_readiness_json url with
    | Ok endpoint | Error endpoint -> endpoint
  in
  { url; endpoint }

let observe ?(run = capture) ?(get = get) ~url () =
  let docker, container = look_at_docker ~run in
  { docker; container; probe = Option.map (probe ~get) url }

let available check =
  match check.probe with
  | Some { endpoint = Answers; url = (_ : string) } -> true
  | Some { endpoint = Refuses_json | Unreachable; url = (_ : string) } | None -> false

(* A container takes a few seconds from start to listening. 30 looks, one a
   second, is a bound on that wait and not a measurement of it. *)
let default_attempts = 30
let default_pause_sec = 1.0

let wait_until_available ?(attempts = default_attempts) ?(pause_sec = default_pause_sec)
    ?(sleep = Unix.sleepf) ?run ?get ~url () =
  let rec look remaining =
    let check = observe ?run ?get ~url () in
    if available check || Option.is_none check.probe || remaining <= 1 then check
    else begin
      sleep pause_sec;
      look (remaining - 1)
    end
  in
  look (max 1 attempts)

let container_label = function
  | Prerequisites.Searxng_absent -> "absent"
  | Prerequisites.Searxng_stopped _ -> "stopped"
  | Prerequisites.Searxng_running _ -> "running"
  | Prerequisites.Searxng_paused -> "paused"
  | Prerequisites.Searxng_restarting -> "restarting"
  | Prerequisites.Searxng_unusable _ -> "unusable"

let endpoint_label = function
  | Answers -> "answers"
  | Refuses_json -> "refuses_json"
  | Unreachable -> "unreachable"

type connection_endpoint = Search_endpoint of endpoint | Engines_unavailable

let search_connection_json body =
  let open Tool_misc_web_search in
  match parse_searxng_json body with
  | Ok _ -> Search_endpoint Answers
  | Error (Server _) -> Engines_unavailable
  | Error (Parse _ | Transport _ | Config _ | Account_refused _) -> Search_endpoint Refuses_json

let connection_fields = function
  | Some (url, endpoint) -> [ "url", `String url; "endpoint", `String endpoint ]
  | None -> [ "url", `Null; "endpoint", `Null ]

let check_connection ?(get = get) ~url () =
  let connect url =
    let endpoint =
      match endpoint_of ~get ~classify_json:search_connection_json url with
      | Ok (Search_endpoint endpoint) | Error endpoint -> endpoint_label endpoint
      | Ok Engines_unavailable -> "engines_unavailable"
    in
    url, endpoint
  in
  `Assoc (("schema", `String "masc.searxng_connection.v1") :: connection_fields (Option.map connect url))

let to_json check =
  let url = Option.map (fun probe -> probe.url) check.probe in
  let json_text = function Some text -> `String text | None -> `Null in
  `Assoc
    ([ ("schema", `String "masc.searxng_readiness.v2")
    ; ("status", `String (if available check then "ready" else "unavailable"))
    ; ("docker", `String (if check.docker then "ready" else "unavailable"))
    ; ("container", `String (container_label check.container))
    ; ("docker_status",
       (match check.container with
        | Prerequisites.Searxng_unusable status -> `String status
        | Prerequisites.Searxng_absent | Prerequisites.Searxng_stopped _
        | Prerequisites.Searxng_running _ | Prerequisites.Searxng_paused
        | Prerequisites.Searxng_restarting -> `Null))
    ; ("container_binding_issue", json_text (Prerequisites.searxng_binding_issue ~url check.container))
    ; ("setting", `String (Web_search_provider.address_key Web_search_provider.Searxng))
    ]
    @ connection_fields (Option.map (fun { url; endpoint } -> url, endpoint_label endpoint) check.probe))
