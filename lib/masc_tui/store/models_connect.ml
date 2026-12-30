open Masc_tui_core
open Masc_tui_protocol
open Wire_models
module Connections = Wire_model_connections

type known = Here of Connections.found | Listed of Connections.service
type item = Known of known | Own_server of { connected : int }
type kept = { found : Connections.found; id : string }
type choosing = { query : string; cursor : int }
type place = Order of string | No_order

type placing = {
  from : choosing;
  known : known;
  model : Connections.suggestion;
  chosen : place option;
}

type field = Address | Label | Key

type own = {
  from : choosing;
  address : string;
  label : string;
  key : string;
  field : field;
}

type page = Choosing of choosing | Placing of placing | Own of own

type t =
  | Reading of string option
  | Unread of Say.t
  | Open of { connections : Connections.t; page : page }

(* {1 What there is} *)

let own_server = Say.make ~ko:"직접 연결 서버" ~en:"Custom server"

let words = function
  | Known (Here { service; label; source; login; same_login_as = _ }) ->
      let from =
        match source with
        | Environment variable | Own_login { variable = Some variable } -> [ variable ]
        | Own_login { variable = None } | Kept_login _ | Local_server -> []
      in
      (service :: label :: from) @ Option.to_list login
  | Known (Listed { name; label; _ }) -> [ name; label ]
  | Own_server _ -> [ own_server.ko; own_server.en ]

let items (connections : Connections.t) ~query =
  let here = List.map (fun found -> Known (Here found)) connections.found in
  let every =
    List.map
      (fun (connectable : Connections.connectable) ->
        match connectable with
        | Service service -> Known (Listed service)
        | Own_server { connected } -> Own_server { connected })
      connections.connectable
  in
  List.filter (fun item -> Models_words.matches ~query (words item)) (here @ every)

let read ?service connections =
  let is_it = function
    | Known (Listed { name; _ }) -> Option.equal String.equal service (Some name)
    | Known (Here _) | Own_server _ -> false
  in
  let cursor =
    Option.value ~default:0 (List.find_index is_it (items connections ~query:""))
  in
  Open { connections; page = Choosing { query = ""; cursor } }

let clamp ~last value = Int.max 0 (Int.min last value)

let current connections ({ query; cursor } : choosing) =
  let items = items connections ~query in
  List.nth_opt items (clamp ~last:(List.length items - 1) cursor)

let kept = function
  | Known (Here ({ source = Kept_login id; _ } as found)) -> Some { found; id }
  | Known
      ( Here { source = Own_login _ | Environment _ | Local_server; _ }
      | Listed _ )
  | Own_server _ ->
      None

let listed (connections : Connections.t) name =
  List.find_map
    (fun (connectable : Connections.connectable) ->
      match connectable with
      | Service service when String.equal service.name name -> Some service
      | Service _ | Own_server _ -> None)
    connections.connectable

let service_of connections = function
  | Here { service; _ } -> listed connections service
  | Listed service -> Some service

let suggested_of connections known =
  Option.bind (service_of connections known) (fun (service : Connections.service) ->
      service.suggested)

(* {1 What choosing one leads to} *)

type next =
  | Page of page
  | Joins of Models_save.joining
  | Enters of Models_entry.t
  | Signs_in of Models_entry.fresh
  | Not_here of { label : string; page : External_url.t option }
  | Only_one of string
  | Misdirected of { service : Connections.service; account : string }
  | Already_here

let way_in (source : Connections.source) : Wire_models_write.way_in =
  match source with
  | Own_login _ -> Own_login
  | Kept_login id -> Kept_login id
  | Environment variable -> Variable variable
  | Local_server -> Nothing_asked

let get_in connections known call =
  let suggested = suggested_of connections known in
  match known with
  | Here { service; label; source; _ } ->
      Joins (Models_entry.joining { service; label; call; suggested } (way_in source))
  | Listed { name; label; way; page; _ } -> (
      let fresh : Models_entry.fresh = { service = name; label; call; suggested } in
      match way with
      | Open -> Joins (Models_entry.joining fresh Nothing_asked)
      | Key -> Enters (Models_entry.key ~page (New fresh))
      | Terminal command -> Enters (Models_entry.command command (New fresh))
      | Login -> Signs_in fresh)

let calling_account settings account =
  let calls (c : Wire_models.call) = String.equal c.account account in
  Models_edit.every_step settings
  |> List.fold_left
       (fun owners (owner, _, (step : Wire_models.step)) ->
         if List.exists calls step.calls && not (List.mem owner owners)
         then owner :: owners else owners)
       []
  |> List.rev

let confirmed (settings : Wire_models.t) ~account ~target ~places ~saved_as =
  let candidates (s : service) =
    List.filter_map
      (fun (a : account) -> if String.equal a.name account then Some (s, a) else None)
      s.accounts
  in
  let matches (s : service) (a : account) =
    match target with
    | `Service name -> String.equal name s.name
    | `Label label -> String.equal label a.label
  in
  let calls_match () =
    let sorted = List.sort Stdlib.compare in
    sorted (calling_account settings account) = sorted (Wire_models_answer.owners places)
  in
  match settings.file with
  | Unread _ | Rejected _ -> None
  | Running | No_model_yet -> (
      match List.concat_map candidates settings.services with
      | [ (s, a) ]
        when String.equal saved_as settings.revision && matches s a && calls_match () ->
          Some s
      | [] | [ _ ] | _ :: _ :: _ -> None)

(* A step that names its accounts does not call another one. *)
let callers (settings : Wire_models.t) service =
  let calls (step : step) =
    String.equal step.spec.service service && Option.is_none step.spec.accounts
  in
  List.filter (fun (order : order) -> List.exists calls order.steps) settings.orders

let orders settings =
  let { Models_rows.used; unused } = Models_rows.orders settings in
  used @ unused

let places settings =
  List.map (fun (order : order) -> Order order.name) (orders settings) @ [ No_order ]

(* What to call first on the new account, while no order would call it. *)
let to_place (settings : Wire_models.t) connections known =
  let name = match known with Here { service; _ } -> service | Listed { name; _ } -> name in
  match settings.orders, callers settings name with
  | [], _ | _ :: _, _ :: _ -> None
  | _ :: _, [] -> suggested_of connections known

let next settings connections from = function
  | Own_server _ -> Page (Own { from; address = ""; label = ""; key = ""; field = Address })
  | Known (Listed { installed = Some false; label; page; _ }) -> Not_here { label; page }
  | Known (Listed ({ takes_another = false; way; name; _ } as service)) -> (
      match way, service.misdirected_accounts with
      | Open, _ -> Already_here
      | (Login | Terminal _ | Key), account :: _ -> Misdirected { service; account }
      | (Login | Terminal _ | Key), [] -> Only_one name)
  | Known ((Here _ | Listed _) as known) -> (
      match to_place settings connections known with
      | Some model ->
          let chosen = Models_pick.first Fun.id (places settings) in
          Page (Placing { from; known; model; chosen })
      | None -> get_in connections known None)

let size_of connections { known; model; _ } =
  let is_it (offer : offer) = String.equal offer.model model.model in
  let offers (service : Connections.service) = service.offers in
  service_of connections known
  |> Option.fold ~none:[] ~some:offers
  |> List.find_opt is_it
  |> Fun.flip Option.bind (fun (offer : offer) -> offer.window)

let models connections { known; model; _ } : Connections.suggestion list =
  let others =
    match service_of connections known with
    | None -> []
    | Some service ->
        List.filter_map
          (fun (offer : offer) : Connections.suggestion option ->
            if offer.takes_tools && Option.is_some offer.window then
              Some { model = offer.model; effort = None }
            else None)
          service.offers
  in
  match suggested_of connections known with
  | None -> [ model ]
  | Some first ->
      first
      :: List.filter
           (fun (other : Connections.suggestion) -> not (String.equal other.model first.model))
           others

let place settings { chosen; _ } = Models_pick.item Fun.id chosen (places settings)

let placed settings connections ({ known; model; _ } as placing) =
  let call = function
    | No_order -> None
    | Order order ->
        Some
          { Wire_models_write.order; model = model.model; effort = model.effort }
  in
  Option.map
    (fun place -> get_in connections known (call place))
    (place settings placing)

type address = Not_written | Not_read | Holds_a_password | At of string

let address_of ({ address; _ } : own) =
  match String.trim address with
  | "" -> Not_written
  | address -> (
      let uri = Uri.of_string address in
      match Uri.scheme uri, Uri.host uri with
      | Some ("http" | "https"), Some host when not (String.equal host "") ->
          if Option.is_some (Uri.userinfo uri) then Holds_a_password
          else At (Option.fold ~none:host ~some:(Printf.sprintf "%s:%d" host) (Uri.port uri))
      | (Some _ | None), (Some _ | None) -> Not_read)

let own_joining ({ address; label; key; _ } as own) : Models_save.joining option =
  match address_of own with
  | Not_written | Not_read | Holds_a_password -> None
  | At host ->
      let or_else other = function "" -> other | text -> text in
      let label = or_else host (String.trim label) in
      let key = match String.trim key with "" -> None | key -> Some key in
      let address = String.trim address in
      Some
        {
          connection = { target = At_address { address; key; label }; call = None };
          label;
          suggested = None;
        }

let key_page settings connections account =
  let its_service =
    Option.bind (Models_words.account_named settings account)
      (fun ((service : service), _) -> listed connections service.name)
  in
  match its_service with
  | Some { way = Key; page; _ } -> page
  | Some { way = Login | Terminal _ | Open; _ } | None -> None

(* {1 Writing and moving} *)

let takes_text = function
  | Open { page = Choosing _ | Own _; _ } -> true
  | Open { page = Placing _; _ } | Reading _ | Unread _ -> false

let write change = function
  | Open { connections; page = Choosing { query; _ } } ->
      Open { connections; page = Choosing { query = change query; cursor = 0 } }
  | Open { connections; page = Own own } ->
      let own =
        match own.field with
        | Address -> { own with address = change own.address }
        | Label -> { own with label = change own.label }
        | Key -> { own with key = change own.key }
      in
      Open { connections; page = Own own }
  | (Open { page = Placing _; _ } | Reading _ | Unread _) as t -> t

let type_text more = write (fun text -> text ^ more)
let backspace = write Models_words.without_last

(* A key is copied whole, so another one takes the place of what is there. *)
let paste text t =
  match t with
  | Open { page = Own { field = Key; _ }; _ } -> write (fun _ -> text) t
  | Open { page = Choosing _ | Placing _ | Own { field = Address | Label; _ }; _ }
  | Reading _ | Unread _ ->
      type_text text t

let move settings by = function
  | Open { connections; page = Choosing { query; cursor } } ->
      let last = List.length (items connections ~query) - 1 in
      Open { connections; page = Choosing { query; cursor = clamp ~last (cursor + by) } }
  | Open { connections; page = Placing placing } ->
      let chosen = Models_pick.move Fun.id by placing.chosen (places settings) in
      Open { connections; page = Placing { placing with chosen } }
  | (Open { page = Own _; _ } | Reading _ | Unread _) as t -> t

(* The one [by] places on, going around. *)
let turned by is_now choices =
  let count = List.length choices in
  Option.bind (List.find_index is_now choices) (fun index ->
      List.nth_opt choices ((((index + by) mod count) + count) mod count))

let turn_model by = function
  | Open { connections; page = Placing placing } as t -> (
      let is_now (other : Connections.suggestion) =
        String.equal other.model placing.model.model
      in
      match turned by is_now (models connections placing) with
      | None -> t
      | Some model -> Open { connections; page = Placing { placing with model } })
  | (Open { page = Choosing _ | Own _; _ } | Reading _ | Unread _) as t -> t

let on_field field = function
  | Open { connections; page = Own own } ->
      Open { connections; page = Own { own with field } }
  | (Open { page = Choosing _ | Placing _; _ } | Reading _ | Unread _) as t -> t

let turn_field by = function
  | Open { page = Own own; _ } as t ->
      Option.fold ~none:t
        ~some:(fun field -> on_field field t)
        (turned by (fun field -> field = own.field) [ Address; Label; Key ])
  | (Open { page = Choosing _ | Placing _; _ } | Reading _ | Unread _) as t -> t
