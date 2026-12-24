module Json = Signal_triggers.Json
module Kind = Signal_triggers.Kind
module Mqtt = Signal_triggers.Mqtt
module Protocol = Signal_triggers.Protocol
module Secret = Signal_triggers.Secret
module Source = Signal_bridge_source
module Text = Signal_triggers.Text
module Web = Signal_bridge_web

let ( let* ) = Result.bind

type route = { id : string; kind : Kind.t; source : Source.t; url : Web.url; secret : Secret.t }

let reads_input (route : route) = match route.source with
  | Stdin_pipe _ -> true
  | Udp _ | Osc _ | Tcp _ | Midi _ | Port_knock _ | Unix_socket _ | Websocket _ | Call_poke _ | Mqtt _ | Sse _
  | Audio_freq _ | Serial_uart _ | Cron_pulse _ | Bluetooth _ | Thunderbolt_usb _ | Fs_watch _ | Net_presence _
  | Git_watch _ | Http_poll _ | Process_watch _ | Power_battery _ -> false

(* What the file gives for one route. *)
type written = {
  id : string;
  kind : string;
  url : string;
  protocol : string;
  secret_env : string;
  arg : string;
  inbound_token_env : string option;
  interval_sec : float option;
  allow_remote_bind : bool;
  allow_unauthenticated_local : bool;
  user_env : string option;
  password_env : string option;
  tls : bool;
}

let refuse format = Printf.ksprintf Result.error format

let is_id text =
  not (String.equal text "")
  && String.for_all (function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '.' | '_' | '-' -> true | _ -> false) text

let is_env_name text =
  not (String.equal text "")
  && (match text.[0] with 'A' .. 'Z' | 'a' .. 'z' | '_' -> true | _ -> false)
  && String.for_all (function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true | _ -> false) text

(* The operator may have written the secret in the place of the name, so the
   name is not repeated. *)
let from_env ?(read = Text.strip) env setting name =
  if not (is_env_name name) then refuse "%s does not name an environment variable" setting
  else match Option.map read (env name) with
    | None | Some "" -> refuse "the environment variable that %s names is empty" setting
    | Some value -> Ok value

(* A token goes into a header. *)
let token_from_env env setting name =
  let* token = from_env env setting name in
  if String.for_all (fun letter -> letter > ' ' && letter < '\127') token then Ok token
  else refuse "the token that %s names holds a character other than visible ASCII" setting

(* A broker compares every letter of a name and a password. A password goes with
   a name (MQTT 3.1.2.9). *)
let login env ~user_env ~password_env =
  let as_written = from_env ~read:Fun.id env in
  match user_env, password_env with
  | None, None -> Ok Mqtt.Anonymous
  | None, Some _ -> Error "password_env needs user_env"
  | Some user, None -> Result.map (fun user -> Mqtt.User user) (as_written "user_env" user)
  | Some user, Some password ->
    let* user = as_written "user_env" user in
    Result.map (fun password -> Mqtt.User_and_password (user, password)) (as_written "password_env" password)

let route ~env written =
  let read =
    let* () = if is_id written.id then Ok () else Error "an id holds letters, digits, dots, _ and - alone" in
    let* kind = Option.to_result (Kind.of_string written.kind)
        ~none:(Printf.sprintf "%S is no kind of signal" written.kind) in
    let* protocol = Option.to_result (Protocol.of_string written.protocol)
        ~none:(Printf.sprintf "%S is no protocol that masc receives" written.protocol) in
    let* url = Web.url written.url in
    let* secret = from_env env "secret_env" written.secret_env in
    let* secret = Secret.of_string protocol secret in
    let* token = match written.inbound_token_env with
      | None -> Ok None
      | Some name -> Result.map Option.some (token_from_env env "inbound_token_env" name) in
    let* login = login env ~user_env:written.user_env ~password_env:written.password_env in
    let* source = Source.read kind
        { arg = written.arg; token; every = written.interval_sec; login; tls = written.tls;
          reach = (if written.allow_remote_bind then Any_address else This_computer);
          no_token = written.allow_unauthenticated_local } in
    Ok { id = written.id; kind; source; url; secret } in
  Result.map_error (Printf.sprintf "route %S: %s" written.id) read

(* -- The file. -- *)

let longest_text = 1_048_576
let most_routes = 64
let names = [ "id"; "kind"; "url"; "protocol"; "secret_env"; "arg"; "inbound_token_env"; "interval_sec";
              "allow_remote_bind"; "allow_unauthenticated_local"; "user_env"; "password_env"; "tls" ]

let written at (value : Yojson.Safe.t) = match value with
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> refuse "route %d is not an object" at
  | `Assoc fields ->
    let wrong name what = refuse "route %d: %s is not %s" at name what in
    let text ?default name = match List.assoc_opt name fields, default with
      | Some (`String text), _ -> Ok text
      | None, Some default -> Ok default
      | (None | Some _), _ -> wrong name "a text" in
    let variable name = match List.assoc_opt name fields with
      | None | Some `Null -> Ok None
      | Some _ -> Result.map Option.some (text name) in
    let truth name = match List.assoc_opt name fields with
      | None -> Ok false
      | Some (`Bool value) -> Ok value
      | Some _ -> wrong name "true or false" in
    (match List.find_opt (fun (name, _) -> not (List.mem name names)) fields with
     | Some (("secret" | "inbound_token" | "user" | "password") as name, _) ->
       refuse "route %d: name the environment variable in %s_env, not the %s itself" at name name
     | Some (name, _) -> refuse "route %d: there is no setting %S" at name
     | None ->
       let* id = text "id" in
       let* kind = text "kind" in
       let* url = text "url" in
       let* protocol = text ~default:"masc_v1" "protocol" in
       let* secret_env = text "secret_env" in
       let* arg = text ~default:"" "arg" in
       let* inbound_token_env = variable "inbound_token_env" in
       let* interval_sec = match List.assoc_opt "interval_sec" fields with
         | None | Some `Null -> Ok None
         | Some (`Int seconds) -> Ok (Some (float_of_int seconds))
         | Some (`Float seconds) -> Ok (Some seconds)
         | Some _ -> wrong "interval_sec" "a number" in
       let* allow_remote_bind = truth "allow_remote_bind" in
       let* allow_unauthenticated_local = truth "allow_unauthenticated_local" in
       let* user_env = variable "user_env" in
       let* password_env = variable "password_env" in
       let* tls = truth "tls" in
       Ok { id; kind; url; protocol; secret_env; arg; inbound_token_env; interval_sec; allow_remote_bind;
            allow_unauthenticated_local; user_env; password_env; tls })

let of_text ~env text =
  if String.length text > longest_text then refuse "a configuration holds at most %d bytes" longest_text
  else
    let* value = Json.of_string text in
    let* routes = match value with
      | `List routes | `Assoc [ "routes", `List routes ] -> Ok routes
      | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
        Error "a configuration is a list of routes, or an object with \"routes\" alone" in
    let count = List.length routes in
    if count < 1 || count > most_routes then refuse "a configuration has 1 to %d routes, not %d" most_routes count
    else
      let* routes = List.fold_right (fun (at, value) routes ->
          let* routes = routes in
          let* written = written at value in
          Result.map (fun route -> route :: routes) (route ~env written))
          (List.mapi (fun at value -> at + 1, value) routes) (Ok []) in
      let ids = List.map (fun (route : route) -> route.id) routes in
      if List.length (List.sort_uniq String.compare ids) < count then Error "two routes have the same id"
      else if List.length (List.filter reads_input routes) > 1 then Error "only one route can read the standard input"
      else Ok routes
