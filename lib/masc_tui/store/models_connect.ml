open Masc_tui_core
open Masc_tui_protocol
open Wire_models
module Connections = Wire_model_connections

type known = Here of Connections.found | Listed of Connections.service
type item = Known of known | Own_server of { connected : int }
type kept = { found : Connections.found; id : string }
type choosing = { query : string; cursor : int }

type placing = {
  from : choosing;
  known : known;
  model : Connections.suggestion;
  cursor : int;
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
type aim = New_account | Into of string

type t =
  | Reading of aim
  | Unread of { aim : aim; why : Say.t }
  | Open of { connections : Connections.t; page : page }

let read connections = Open { connections; page = Choosing { query = ""; cursor = 0 } }

(* {1 What there is} *)

let own_server = Say.make ~ko:"내 서버" ~en:"A server of your own"

let words = function
  | Known (Here { service; label; source; login; same_login_as = _ }) ->
      let from =
        match source with
        | Environment variable -> [ variable ]
        | Own_login | Kept_login _ | Local_server -> []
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

let clamp ~last value = Int.max 0 (Int.min last value)

let current connections ({ query; cursor } : choosing) =
  let items = items connections ~query in
  List.nth_opt items (clamp ~last:(List.length items - 1) cursor)

let kept = function
  | Known (Here ({ source = Kept_login id; _ } as found)) -> Some { found; id }
  | Known
      ( Here { source = Own_login | Environment _ | Local_server; _ }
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
  | Not_here of { label : string; page : string option }
  | Only_one of string
  | Already_here

let way_in (source : Connections.source) : Wire_models_write.way_in =
  match source with
  | Own_login -> Own_login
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

(* What to call first on the new account, while no order calls its service. *)
let to_place (settings : Wire_models.t) connections known =
  let name = match known with Here { service; _ } -> service | Listed { name; _ } -> name in
  let calls (order : order) =
    List.exists (fun (step : step) -> String.equal step.spec.service name) order.steps
  in
  match settings.orders with
  | [] -> None
  | _ :: _ as orders when List.exists calls orders -> None
  | _ :: _ -> suggested_of connections known

let next settings connections from = function
  | Own_server _ -> Page (Own { from; address = ""; label = ""; key = ""; field = Address })
  | Known (Listed { takes_another = false; way; name; _ }) -> (
      match way with
      | Open -> Already_here
      | Login | Terminal _ | Key -> Only_one name)
  | Known (Listed { installed = Some false; label; page; _ }) -> Not_here { label; page }
  | Known ((Here _ | Listed _) as known) -> (
      match to_place settings connections known with
      | Some model -> Page (Placing { from; known; model; cursor = 0 })
      | None -> get_in connections known None)

let orders settings =
  let { Models_rows.used; unused } = Models_rows.orders settings in
  used @ unused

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

let placed settings connections { known; model; cursor; _ } =
  let call =
    Option.map
      (fun (order : order) : Wire_models_write.first_call ->
        { order = order.name; model = model.model; effort = model.effort })
      (List.nth_opt (orders settings) cursor)
  in
  get_in connections known call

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

type again = Through of Models_entry.t | By_login

(* A server a person connected by its address is not listed. *)
let again settings connections account =
  let into = Models_entry.Again account in
  let service = Option.map fst (Models_words.account_named settings account) in
  let way =
    Option.bind service (fun (service : service) -> listed connections service.name)
  in
  match service, way with
  | Some { kind = Api; _ }, _ ->
      let page =
        Option.bind way (fun (service : Connections.service) ->
            match service.way with
            | Key -> service.page
            | Login | Terminal _ | Open -> None)
      in
      Through (Models_entry.key ~page into)
  | _, Some { way = Terminal command; _ } -> Through (Models_entry.command command into)
  | (Some { kind = Client; _ } | None), (Some { way = Login | Key | Open; _ } | None) ->
      By_login

(* {1 Writing and moving} *)

let follow ~before ~after = function
  | Open { connections; page = Placing placing } ->
      let named name (order : order) = String.equal order.name name in
      let now = orders after in
      let cursor =
        match List.nth_opt (orders before) placing.cursor with
        | None -> List.length now
        | Some { name; _ } -> Option.value ~default:0 (List.find_index (named name) now)
      in
      Open { connections; page = Placing { placing with cursor } }
  | (Open { page = Choosing _ | Own _; _ } | Reading _ | Unread _) as t -> t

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

let move settings by = function
  | Open { connections; page = Choosing { query; cursor } } ->
      let last = List.length (items connections ~query) - 1 in
      Open { connections; page = Choosing { query; cursor = clamp ~last (cursor + by) } }
  | Open { connections; page = Placing placing } ->
      let last = List.length (orders settings) in
      let cursor = clamp ~last (placing.cursor + by) in
      Open { connections; page = Placing { placing with cursor } }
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

let without_key = function
  | Open { connections; page = Own own } ->
      Open { connections; page = Own { own with key = ""; field = Key } }
  | (Open { page = Choosing _ | Placing _; _ } | Reading _ | Unread _) as t -> t
