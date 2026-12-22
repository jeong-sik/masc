open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Models_items

type purpose =
  | Change of Models_edit.at
  | Add of owner
  | First_of of string option
  | Everywhere of { service : string; model : string }
  | Describe of { service : string; model : string }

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
  listings : listings;
}

(* {1 The list} *)

(* For an internal job nothing is asked of the model. *)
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

let needs_tools settings t = List.mem Tools (needs settings t.purpose)

(* The service and the model that are called now. *)
let present = function
  | Change { was; _ } -> Some (was.service, was.model)
  | Everywhere { service; model } | Describe { service; model } -> Some (service, model)
  | Add _ | First_of _ -> None

let wanted settings t =
  match t.purpose with
  | Describe { service; model } -> Only { service; model }
  | Change _ | Add _ | First_of _ | Everywhere _ ->
      Any { needs = needs settings t.purpose; now = present t.purpose }

let items settings t =
  Models_items.items settings (wanted settings t) t.listings ~query:t.query

let unfit settings t =
  Models_items.unfit settings (wanted settings t) t.listings ~query:t.query

let clamp ~last value = Int.max 0 (Int.min last value)

let under_cursor settings t =
  let items = items settings t in
  List.nth_opt items (clamp ~last:(List.length items - 1) t.cursor)

let current settings t =
  match under_cursor settings t with
  | Some (Line line) -> Some line
  | Some (More _) | None -> None

let listed_as t = said_of t.listings

(* {1 How hard it reasons} *)

let manner_of (spec : spec) =
  match spec.effort, spec.thinking with
  | Some effort, (Some _ | None) -> Reasons effort
  | None, Some on -> Thinks on
  | None, None -> Up_to_service

(* The efforts it takes, and whether its thinking can be turned off. *)
let said_of_effort = function
  | Offered { offer = { efforts; thinking_switch; _ }; _ }
  | Listed { model = { efforts; thinking_switch; _ }; _ } ->
      (efforts, thinking_switch)
  | Written _ -> (None, false)

let nobody_says line =
  match (service_of line).kind, said_of_effort line with
  | Api, (None, false) -> true
  | Api, ((Some _ | None), true | Some _, false) | Client, _ -> false

let manners t line =
  let taken =
    match said_of_effort line with
    | Some (_ :: _ as efforts), (true | false) ->
        List.map (fun effort -> Reasons effort) efforts
    | (Some [] | None), true -> [ Thinks true; Thinks false ]
    | Some [], false -> []
    (* Nobody says, so a person who knows can. *)
    | None, false -> List.map (fun effort -> Reasons effort) all_efforts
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

(* With an effort of [none] a step turns the thinking off, also of a model that
   only has the switch for it. *)
let among taken = function
  | Reasons Effort_none when List.mem (Thinks false) taken -> Thinks false
  | (As_each_step_says | Up_to_service | Reasons _ | Thinks _) as manner -> manner

let manner t line =
  match manners t line with
  | [] -> None
  | first :: _ as taken ->
      let asked = among taken t.manner in
      Some (if List.mem asked taken then asked else first)

let keeps_manner t line was =
  manner t line = Some (among (manners t line) (manner_of was))

let efforts_to_state settings t line =
  let chosen =
    match manner t line, t.purpose with
    | Some (Reasons effort), _ -> [ effort ]
    | Some As_each_step_says, Everywhere { service; model } ->
        let steps = Models_edit.steps_calling settings ~service ~model in
        let says effort (at : Models_edit.at) = at.was.effort = Some effort in
        List.filter (fun effort -> List.exists (says effort) steps) all_efforts
    | Some As_each_step_says, (Change _ | Add _ | First_of _ | Describe _)
    | (Some (Up_to_service | Thinks _) | None), _ ->
        []
  in
  match chosen with
  | _ :: _ when nobody_says line -> Some chosen
  | [] | _ :: _ -> None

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

let on settings is_it t =
  { t with cursor = Option.value ~default:0 (List.find_index is_it (items settings t)) }

let is_model ~service ~model = function
  | Line line ->
      String.equal (service_of line).name service && String.equal (model_of line) model
  | More _ -> false

let is_account name = function
  | More { account; _ } -> String.equal account.name name
  | Line _ -> false

let on_model settings ~service ~model = on settings (is_model ~service ~model)

let on_same settings item =
  match item with
  | Line line -> on_model settings ~service:(service_of line).name ~model:(model_of line)
  | More { account; _ } -> on settings (is_account account.name)

let follow ~before ~after t =
  Option.fold ~none:t ~some:(fun item -> on_same after item t) (under_cursor before t)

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
      listings = [];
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

let look_at settings ~account = on settings (is_account account)

let move settings by t =
  { t with cursor = clamp ~last:(List.length (items settings t) - 1) (t.cursor + by) }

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

let ask ?said t =
  match t.question, (said : Wire_model_listing.model option) with
  | Some _, _ -> t
  | None, None -> { t with question = Some { window = ""; tools = None } }
  | None, Some { window; takes_tools = tools; _ } ->
      let window = Option.fold ~none:"" ~some:string_of_int window in
      { t with question = Some { window; tools } }

let stop_asking t = { t with question = None }

(* {1 Models the catalog does not know} *)

(* Stays on the line it is on: what was listed before is above the account. *)
let with_listing settings ~account listing t =
  let now = under_cursor settings t in
  let t = { t with listings = (account, listing) :: List.remove_assoc account t.listings } in
  Option.fold ~none:t ~some:(fun item -> on_same settings item t) now

let ask_account settings ~account = with_listing settings ~account Asked

let heard settings ~account result t =
  match List.assoc_opt account t.listings with
  | Some (Answered _ | Not_answered _) | None -> t
  | Some Asked -> (
      let waits =
        Option.fold ~none:false ~some:(is_account account) (under_cursor settings t)
      in
      let listing =
        match result with Ok models -> Answered models | Error why -> Not_answered why
      in
      let t = with_listing settings ~account listing t in
      let is_its = function
        | Line (Listed { service; _ }) ->
            List.exists (fun (a : account) -> String.equal a.name account) service.accounts
        | Line (Offered _ | Written _) | More _ -> false
      in
      match List.find_index is_its (items settings t) with
      | Some cursor when waits -> { t with cursor }
      | Some _ | None -> t)

let lost ~reason t =
  let after = function
    | account, Asked -> (account, Not_answered reason)
    | (_, (Answered _ | Not_answered _)) as listing -> listing
  in
  { t with listings = List.map after t.listings }
