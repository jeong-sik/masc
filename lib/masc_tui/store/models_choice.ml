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
  cursor : int option;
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

(* What is called now, which stays in the list whatever it can do, and also when
   its service offers it no more. *)
let present = function
  | Change { was; _ } -> Some (was.service, was.model)
  | Everywhere { service; model } | Describe { service; model } -> Some (service, model)
  | Add _ | First_of _ -> None

let is_present t line =
  Option.equal
    (fun (service, model) (service', model') ->
      String.equal service service' && String.equal model model')
    (present t.purpose)
    (Some ((service_of line).name, model_of line))

let fits ~needs t line offer =
  match t.purpose with
  | Describe _ -> is_present t line
  | Change _ | Add _ | First_of _ | Everywhere _ ->
      is_present t line || List.for_all (meets offer) needs

(* An order that calls the model asks it of the model wherever else it is put. *)
let needs_tools settings t line =
  let called =
    Models_edit.steps_calling settings ~service:(service_of line).name ~model:(model_of line)
  in
  List.mem Tools
    (needs settings t.purpose
    @ List.concat_map (fun (at : Models_edit.at) -> needs_of at.owner) called)

let offers (service : service) model =
  List.exists (fun (offer : offer) -> String.equal offer.model model) service.offers

let lines (settings : Wire_models.t) t =
  let needs = needs settings t.purpose in
  let is_wanted (service : service) model =
    Models_words.matches ~query:t.query [ service.label; service.name; model ]
  in
  let no_more_offered (service : service) =
    match present t.purpose with
    | Some (name, model)
      when String.equal name service.name
           && (not (offers service model))
           && is_wanted service model ->
        [ Written { service; model } ]
    | Some _ | None -> []
  in
  let of_service (service : service) =
    let offered (offer : offer) =
      let line = Offered { service; offer } in
      if fits ~needs t line offer && is_wanted service offer.model then Some line
      else None
    in
    no_more_offered service @ List.filter_map offered service.offers
  in
  let offered = List.concat_map of_service settings.services in
  let written =
    match String.trim t.query with
    | "" -> []
    | model when String.contains model ' ' -> []
    | model ->
        List.filter_map
          (fun (service : service) ->
            let line = Written { service; model } in
            if offers service model || is_present t line then None else Some line)
          settings.services
  in
  offered @ written

let clamp ~last value = Int.max 0 (Int.min last value)

let current settings t =
  let lines = lines settings t in
  Option.bind t.cursor (fun cursor ->
      List.nth_opt lines (clamp ~last:(List.length lines - 1) cursor))

(* {1 How hard it reasons} *)

let manner_of (spec : spec) =
  match spec.effort, spec.thinking with
  | Some effort, (Some _ | None) -> Reasons effort
  | None, Some on -> Thinks on
  | None, None -> Up_to_service

(* The step as it stands, while the line is still what it calls. *)
let own t line =
  match t.purpose with
  | Change { was; _ } when is_present t line -> Some was
  | Change _ | Add _ | First_of _ | Everywhere _ | Describe _ -> None

(* What the model takes, as far as somebody says. *)
let taken_manners t line =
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

let unlisted_manner t line =
  match Option.map manner_of (own t line) with
  | Some ((Reasons _ | Thinks _) as manner)
    when not (List.mem manner (taken_manners t line)) ->
      Some manner
  | Some (As_each_step_says | Up_to_service | Reasons _ | Thinks _) | None -> None

let manners t line =
  match taken_manners t line, unlisted_manner t line with
  | taken, None -> taken
  | [], Some manner -> [ Up_to_service; manner ]
  | (_ :: _ as taken), Some manner -> taken @ [ manner ]

let names_manner manners =
  let is_effort = function
    | Reasons _ -> true
    | As_each_step_says | Up_to_service | Thinks _ -> false
  in
  if List.exists is_effort manners then Say.make ~ko:"추론 강도" ~en:"Effort"
  else Say.make ~ko:"생각하기" ~en:"Thinking"

let manner t line =
  match manners t line with
  | [] -> None
  | first :: _ as taken ->
      Some (if List.mem t.manner taken then t.manner else first)

(* {1 Who answers} *)

(* The accounts the step names, which another model of its service keeps. *)
let own_accounts t (service : service) =
  match t.purpose with
  | Change { was; _ } when String.equal was.service service.name -> was.accounts
  | Change _ | Add _ | First_of _ | Everywhere _ | Describe _ -> None

let callers t line =
  match t.purpose with
  | Everywhere _ | Describe _ -> []
  | Change _ | Add _ | First_of _ -> (
      let service = service_of line in
      let alone = List.map (fun (a : account) -> Some [ a.name ]) service.accounts in
      match own_accounts t service, alone with
      | None, ([] | [ _ ]) -> []
      | Some _ as own, _ when not (List.mem own alone) -> None :: own :: alone
      | (Some _ | None), _ -> None :: alone)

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

let accounts_left settings t line =
  match t.purpose with
  | Everywhere { service; model } when leaves_service t line ->
      List.concat_map
        (fun (at : Models_edit.at) -> Option.value ~default:[] at.was.accounts)
        (Models_edit.steps_calling settings ~service ~model)
      |> List.sort_uniq String.compare
  | Everywhere _ | Change _ | Add _ | First_of _ | Describe _ -> []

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
  { t with cursor = List.find_index same (lines settings t) }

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
      cursor = Some 0;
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

(* While a question about the line is open, nobody sees the list. *)
let move settings by t =
  match t.question with
  | Some _ -> t
  | None ->
      let last = List.length (lines settings t) - 1 in
      let there = match t.cursor with None -> 0 | Some cursor -> cursor + by in
      { t with cursor = Some (clamp ~last there) }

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
  | None -> { t with query = t.query ^ text; cursor = Some 0 }

let backspace t =
  match t.question with
  | Some question ->
      { t with question = Some { question with window = Models_words.without_last question.window } }
  | None -> { t with query = Models_words.without_last t.query; cursor = Some 0 }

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
