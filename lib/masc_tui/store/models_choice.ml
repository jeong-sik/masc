open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write

type purpose =
  | Change of Models_edit.at
  | Add of owner
  | First_of of string option
  | Everywhere of { service : string; model : string }
  | Describe of { service : string; model : string }

type line =
  | Offered of { service : service; offer : offer }
  | Written of { service : service; model : string }

type manner = As_each_step_says | Up_to_service | Reasons of effort | Thinks of bool
type question = { window : string; tools : bool option }

type t = {
  purpose : purpose;
  query : string;
  cursor : int;
  manner : manner;
  accounts : string list option;
  drops_values : bool;
  question : question option;
}

let service_of = function Offered { service; _ } | Written { service; _ } -> service
let model_of = function Offered { offer; _ } -> offer.model | Written { model; _ } -> model

(* {1 The list} *)

(* What a model has to do where it is put. For an internal job nothing is asked
   of it. *)
type need = Tools | Images of media_seat

let needs_of = function
  | In_order _ -> [ Tools ]
  | In_job _ -> []
  | In_seat seat -> [ Images seat ]

let needs settings = function
  | First_of _ -> [ Tools ]
  | Change { owner; _ } | Add owner -> needs_of owner
  | Everywhere { service; model } | Describe { service; model } ->
      List.concat_map
        (fun (at : Models_edit.at) -> needs_of at.owner)
        (Models_edit.steps_calling settings ~service ~model)

(* Of images the catalog does not always know, and those models stay. *)
let meets (offer : offer) = function
  | Tools -> offer.takes_tools
  | Images Reads_images -> offer.takes_images <> Some false
  | Images Makes_images -> offer.makes_images <> Some false

(* What is called now, which stays in the list whatever it can do. *)
let present = function
  | Change { was; _ } -> Some (was.service, was.model)
  | Everywhere { service; model } | Describe { service; model } -> Some (service, model)
  | Add _ | First_of _ -> None

let fits ~needs purpose (service : service) (offer : offer) =
  let is_present =
    Option.equal
      (fun (s, m) (s', m') -> String.equal s s' && String.equal m m')
      (present purpose)
      (Some (service.name, offer.model))
  in
  match purpose with
  | Describe _ -> is_present
  | Change _ | Add _ | First_of _ | Everywhere _ ->
      is_present || List.for_all (meets offer) needs

let needs_tools settings t = List.mem Tools (needs settings t.purpose)

let lines (settings : Wire_models.t) t =
  let needs = needs settings t.purpose in
  let offered =
    List.concat_map
      (fun (service : service) ->
        List.filter_map
          (fun (offer : offer) ->
            if
              fits ~needs t.purpose service offer
              && Models_words.matches ~query:t.query
                   [ service.label; service.name; offer.model ]
            then Some (Offered { service; offer })
            else None)
          service.offers)
      settings.services
  in
  let written =
    match String.trim t.query with
    | "" -> []
    | model when String.contains model ' ' -> []
    | model ->
        List.filter_map
          (fun (service : service) ->
            if
              List.exists
                (fun (offer : offer) -> String.equal offer.model model)
                service.offers
            then None
            else Some (Written { service; model }))
          settings.services
  in
  offered @ written

let clamp ~last value = Int.max 0 (Int.min last value)

let current settings t =
  let lines = lines settings t in
  List.nth_opt lines (clamp ~last:(List.length lines - 1) t.cursor)

(* {1 How hard it reasons} *)

let manner_of (spec : spec) =
  match spec.effort, spec.thinking with
  | Some effort, (Some _ | None) -> Reasons effort
  | None, Some on -> Thinks on
  | None, None -> Up_to_service

let manners t line =
  let taken =
    match line with
    | Offered { offer = { efforts = Some efforts; _ }; _ } when efforts <> [] ->
        List.map (fun effort -> Reasons effort) efforts
    | Offered { offer = { thinking_switch = true; _ }; _ } ->
        [ Thinks true; Thinks false ]
    | Offered { offer = { efforts = Some _; _ }; _ } -> []
    | Offered { offer = { efforts = None; _ }; _ } | Written _ ->
        (* The service does not say, so a person who knows can. *)
        List.map (fun effort -> Reasons effort) all_efforts
  in
  let plain = if taken = [] then [] else Up_to_service :: taken in
  match t.purpose with
  | Describe _ -> []
  | Everywhere _ when plain <> [] -> As_each_step_says :: plain
  | Everywhere _ | Change _ | Add _ | First_of _ -> plain

let names_manner manners =
  let is_switch = function
    | Thinks _ -> true
    | As_each_step_says | Up_to_service | Reasons _ -> false
  in
  if List.exists is_switch manners then Say.make ~ko:"생각하기" ~en:"Thinking"
  else Say.make ~ko:"추론 강도" ~en:"Effort"

let manner t line =
  match manners t line with
  | [] -> None
  | first :: _ as taken ->
      Some (if List.mem t.manner taken then t.manner else first)

(* {1 Who answers} *)

let callers t line =
  match t.purpose with
  | Everywhere _ | Describe _ -> []
  | Change _ | Add _ | First_of _ -> (
      let service = service_of line in
      match service.accounts with
      | [] | [ _ ] -> []
      | _ :: _ :: _ as accounts ->
          let alone = List.map (fun (a : account) -> Some [ a.name ]) accounts in
          let present =
            match t.purpose with
            | Change { was = { accounts = Some _ as own; service = name; _ }; _ }
              when String.equal name service.name && not (List.mem own alone) ->
                [ own ]
            | Change _ | Add _ | First_of _ | Everywhere _ | Describe _ -> []
          in
          (None :: present) @ alone)

let caller t line = if List.mem t.accounts (callers t line) then t.accounts else None

(* {1 What is sent along} *)

(* Each value the steps send of their own, once. *)
let own_values settings t =
  match t.purpose with
  | Change { was; _ } -> was.request
  | Everywhere { service; model } ->
      List.concat_map
        (fun (at : Models_edit.at) -> at.was.request)
        (Models_edit.steps_calling settings ~service ~model)
      |> List.fold_left
           (fun values value -> if List.mem value values then values else values @ [ value ])
           []
  | Add _ | First_of _ | Describe _ -> []

let leaves_service t line =
  match present t.purpose with
  | Some (service, _) -> not (String.equal service (service_of line).name)
  | None -> false

let left_behind settings t line =
  if leaves_service t line then own_values settings t else []

let values settings t line =
  match t.purpose with
  | Everywhere _ when not (leaves_service t line) -> own_values settings t
  | Everywhere _ | Change _ | Add _ | First_of _ | Describe _ -> []

let turn_values t = { t with drops_values = not t.drops_values }

(* {1 Moving} *)

let on_model settings ~service ~model t =
  let same line =
    String.equal (service_of line).name service && String.equal (model_of line) model
  in
  let cursor = List.find_index same (lines settings t) in
  { t with cursor = Option.value cursor ~default:0 }

let follow ~before ~after t =
  match current before t with
  | None -> t
  | Some line ->
      on_model after ~service:(service_of line).name ~model:(model_of line) t

let start settings purpose =
  let t =
    {
      purpose;
      query = "";
      cursor = 0;
      manner = Up_to_service;
      accounts = None;
      drops_values = false;
      question = None;
    }
  in
  match purpose with
  | Change { was; _ } ->
      on_model settings ~service:was.service ~model:was.model
        { t with manner = manner_of was; accounts = was.accounts }
  | Everywhere { service; model } ->
      on_model settings ~service ~model { t with manner = As_each_step_says }
  | Add _ | First_of _ -> t
  | Describe _ -> { t with question = Some { window = ""; tools = None } }

let suggest settings ~service ({ model; effort } : Wire_model_connections.suggestion) t =
  let manner =
    Option.fold ~none:t.manner ~some:(fun effort -> Reasons effort) effort
  in
  on_model settings ~service ~model { t with manner }

let move settings by t =
  { t with cursor = clamp ~last:(List.length (lines settings t) - 1) (t.cursor + by) }

(* The choice [by] places on from [now], going around. *)
let turn by now choices =
  match List.length choices with
  | 0 -> None
  | count ->
      let index =
        Option.value ~default:0 (List.find_index (fun choice -> choice = now) choices)
      in
      List.nth_opt choices ((((index + by) mod count) + count) mod count)

let turn_manner settings by t =
  match current settings t with
  | None -> t
  | Some line -> (
      match Option.bind (manner t line) (fun now -> turn by now (manners t line)) with
      | None -> t
      | Some manner -> { t with manner })

let turn_accounts settings by t =
  match current settings t with
  | None -> t
  | Some line -> (
      match turn by (caller t line) (callers t line) with
      | None -> t
      | Some accounts -> { t with accounts })

let type_text text t =
  match t.question with
  | Some question -> { t with question = Some { question with window = question.window ^ text } }
  | None -> { t with query = t.query ^ text; cursor = 0 }

let backspace t =
  match t.question with
  | Some question ->
      { t with question = Some { question with window = Models_words.without_last question.window } }
  | None -> { t with query = Models_words.without_last t.query; cursor = 0 }

let turn_tools t =
  match t.question with
  | None -> t
  | Some question ->
      let tools = match question.tools with None | Some false -> true | Some true -> false in
      { t with question = Some { question with tools = Some tools } }

let ask t =
  match t.question with
  | Some _ -> t
  | None -> { t with question = Some { window = ""; tools = None } }

let stop_asking t = { t with question = None }
