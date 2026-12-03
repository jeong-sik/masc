(* Ollama's own variable. Llm_provider.Discovery looks for a local Ollama under
   the same name, so the two read one definition. *)
let host_env_var = Llm_provider.Discovery.ollama_host_env_var

(* How Ollama reads its own variable: a value without a scheme and port is
   port 11434, where Ollama listens unless told otherwise
   (https://docs.ollama.com/faq). This parses OLLAMA_HOST; it does not say
   where this workspace's Ollama runs. That is [providers.ollama] in
   runtime.toml. *)
let port_when_unwritten = 11434

let has_scheme_separator s =
  let len = String.length s in
  let rec loop i =
    if i + 2 >= len
    then false
    else if s.[i] = ':' && s.[i + 1] = '/' && s.[i + 2] = '/'
    then true
    else loop (i + 1)
  in
  loop 0
;;

let parse_port_only raw =
  let port_str =
    String.sub raw 1 (String.length raw - 1)
    |> Host_address.trim_trailing_slashes
  in
  match int_of_string_opt port_str with
  | Some port
    when port >= 1 && port <= 65535 && String.equal (string_of_int port) port_str ->
    Some port
  | Some _ | None -> None
;;

let normalize_host_url raw =
  let trimmed = String.trim raw in
  if trimmed = ""
  then None
  else (
    let lower = String.lowercase_ascii trimmed in
    let has_http_scheme =
      String.starts_with ~prefix:"http://" lower
      || String.starts_with ~prefix:"https://" lower
    in
    if (not has_http_scheme) && has_scheme_separator trimmed
    then None
    else if (not has_http_scheme) && String.starts_with ~prefix:":" trimmed
    then
      Option.map
        (fun port ->
           Printf.sprintf "http://%s:%d" Host_address.loopback_peer port)
        (parse_port_only trimmed)
    else (
      let candidate =
        if has_http_scheme
        then trimmed
        else (
          let bare = Host_address.trim_trailing_slashes trimmed in
          if bare = "" then "" else "http://" ^ bare)
      in
      if candidate = ""
      then None
      else (
        let uri = Uri.of_string candidate in
        match Uri.host uri with
        | None -> None
        | Some host when String.trim host = "" -> None
        | Some host ->
          let uri =
            Uri.with_scheme uri (Option.map String.lowercase_ascii (Uri.scheme uri))
          in
          let uri =
            if (not has_http_scheme) && Option.is_none (Uri.port uri)
            then
              Uri.with_port uri (Some port_when_unwritten)
            else uri
          in
          let normalized_host = Host_address.normalize_advertised_host host in
          let uri =
            if String.equal normalized_host host
            then uri
            else Uri.with_host uri (Some normalized_host)
          in
          Some (Uri.to_string uri |> Host_address.trim_trailing_slashes))))
;;

let resolve_server_url ?(getenv = Sys.getenv_opt) () =
  match getenv host_env_var with
  | None -> Ok None
  | Some raw when String.trim raw = "" -> Ok None
  | Some raw ->
    (match normalize_host_url raw with
     | Some url -> Ok (Some url)
     | None ->
       Error
         (host_env_var
          ^ " is set but is not an Ollama address (host, host:port, :port or an \
             http(s) URL)"))
;;

let default_model = Env_config_core.get_string ~default:"" "OLLAMA_DEFAULT_MODEL"

let local_provider_id = "ollama"
let cloud_provider_id = "ollama_cloud"

let declared_endpoint config provider_id =
  match config with
  | None -> Error "no runtime configuration is loaded, so no Ollama address is known"
  | Some config ->
    (match Runtime_schema.provider_of_id config provider_id with
     | None ->
       Error
         (Printf.sprintf
            "runtime.toml declares no [providers.%s]; declare its endpoint"
            provider_id)
     | Some { Runtime_schema.transport = Runtime_schema.Http endpoint; _ } ->
       Ok (Host_address.trim_trailing_slashes endpoint)
     | Some { Runtime_schema.transport = Runtime_schema.Cli _; _ } ->
       Error
         (Printf.sprintf
            "[providers.%s] in runtime.toml names a command, not an HTTP endpoint"
            provider_id))
;;

let local ?getenv config =
  match resolve_server_url ?getenv () with
  | Error _ as error -> error
  | Ok (Some url) -> Ok url
  | Ok None -> declared_endpoint config local_provider_id
;;

let cloud config = declared_endpoint config cloud_provider_id
