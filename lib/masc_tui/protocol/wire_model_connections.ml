open Wire_models
open Wire_models_reader
module G = Model_settings_graphql_t

type source =
  | Own_login of { variable : string option }
  | Kept_login of string
  | Environment of string
  | Local_server

type found = {
  service : string;
  label : string;
  source : source;
  login : string option;
  same_login_as : string list;
}

type way = Login | Terminal of string | Key | Open
type suggestion = { model : string; effort : effort option }

type service = {
  name : string;
  label : string;
  billing : billing;
  way : way;
  installed : bool option;
  misdirected_accounts : string list;
  page : Masc_tui_core.External_url.t option;
  connected : int;
  takes_another : bool;
  suggested : suggestion option;
  offers : offer list;
}

type connectable = Service of service | Own_server of { connected : int }
type t = { found : found list; connectable : connectable list }

let ( let* ) = Result.bind

(* What a value of an enum comes with, or an error naming what is missing. *)
let given path ~for_ = Option.to_result ~none:(Printf.sprintf "%s: missing for %s" path for_)

let source path (f : G.found_account) =
  let* kind =
    closed
      [
        (`Own, "OWN_LOGIN");
        (`Kept, "KEPT_LOGIN");
        (`Environment, "ENVIRONMENT");
        (`Local, "LOCAL_SERVER");
      ]
      (path ^ ".source") f.source
  in
  match kind with
  | `Own -> Ok (Own_login { variable = f.variable })
  | `Kept ->
      let* login = given (path ^ ".keptLogin") ~for_:f.source f.kept_login in
      Ok (Kept_login login)
  | `Environment ->
      let* variable = given (path ^ ".variable") ~for_:f.source f.variable in
      Ok (Environment variable)
  | `Local -> Ok Local_server

let found path (f : G.found_account) : (found, string) result =
  let* source = source path f in
  Ok
    {
      service = f.service;
      label = f.label;
      source;
      login = f.login;
      same_login_as = f.same_login_as;
    }

let suggestion path (s : G.suggestion) : (suggestion, string) result =
  let* effort = optional (effort (path ^ ".effort")) s.effort in
  Ok { model = s.model; effort }

let service path (s : G.connectable_service) way =
  let* name = given (path ^ ".service") ~for_:s.by s.service in
  let* billing = billing (path ^ ".billing") s.billing in
  let* suggested = optional (suggestion (path ^ ".suggested")) s.suggested in
  let* offers = each (path ^ ".offers") offer s.offers in
  Ok
    (Service
       {
         name;
         label = s.label;
         billing;
         way;
         installed = s.installed;
         misdirected_accounts = s.misdirected_accounts;
         page = Option.bind s.page Masc_tui_core.External_url.of_string;
         connected = s.connected;
         takes_another = s.takes_another;
         suggested;
         offers;
       })

let connectable path (s : G.connectable_service) =
  let* by =
    closed
      [
        (`Login, "LOGIN");
        (`Terminal, "TERMINAL");
        (`Key, "KEY");
        (`Address, "ADDRESS");
        (`Open, "OPEN");
      ]
      (path ^ ".by") s.by
  in
  match by with
  | `Address -> Ok (Own_server { connected = s.connected })
  | `Login -> service path s Login
  | `Terminal ->
      let* command = given (path ^ ".command") ~for_:s.by s.command in
      service path s (Terminal command)
  | `Key -> service path s Key
  | `Open -> service path s Open

let path = Model_connections_graphql_query.get_path

let connections (c : G.model_connections) =
  let* found = each "found" found c.found in
  let* connectable = each "services" connectable c.services in
  Ok { found; connectable }

let decode json =
  let* data = Planning_graphql_normalize.extract_data json in
  match
    Model_settings_graphql_j.model_connections_query_root_of_string
      (Yojson.Safe.to_string data)
  with
  | (root : G.model_connections_query_root) -> connections root.model_connections
  | exception Atdgen_runtime.Oj_run.Error message ->
      Error ("modelConnections: " ^ message)
  | exception Yojson.Json_error message -> Error ("modelConnections: " ^ message)
