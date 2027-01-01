open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Models_items

type chosen = { call : Models_edit.call; limit : int option }

type purpose =
  | Change of Models_edit.at
  | Add of owner
  | New_order of { for_everybody : bool; chosen : chosen list }
  | Everywhere of { service : string; model : string }
  | Describe of { service : string; model : string }

type manner = As_each_step_says | Up_to_service | Reasons of effort | Thinks of bool
type question = { window : string; tools : bool option; images : bool option }

type focus = First_match | On_line of int | Finish_order | No_selection | Listing_expired

type t = {
  purpose : purpose;
  query : string;
  focus : focus;
  manner : manner;
  accounts : string list option;
  drops_values : bool;
  question : question option;
  listings : listings;
  leads : string option;
}

(* {1 What the model is for} *)

(* For an internal job nothing is asked of the model. *)
let needs_of = function
  | In_order _ -> [ Tools ]
  | In_job _ -> []
  | In_seat seat -> [ Images seat ]

let needs settings t =
  match t.purpose with
  | New_order _ -> [ Tools ]
  | Change { owner; _ } | Add owner -> needs_of owner
  | Everywhere { service; model } | Describe { service; model } ->
      List.concat_map
        (fun (at : Models_edit.at) -> needs_of at.owner)
        (Models_edit.steps_calling settings ~service ~model)

(* What is called now, which stays in the list whatever it can do, and also when
   its service offers it no more. *)
let present = function
  | Change { was; _ } -> Some (was.service, was.model)
  | Everywhere { service; model } | Describe { service; model } -> Some (service, model)
  | Add _ | New_order _ -> None

let is_present t line =
  Option.equal
    (fun (service, model) (service', model') ->
      String.equal service service' && String.equal model model')
    (present t.purpose)
    (Some ((service_of line).name, model_of line))

(* What calls the model already asks the same of it wherever else it is put. *)
let has_to settings t line need =
  let called =
    Models_edit.steps_calling settings ~service:(service_of line).name ~model:(model_of line)
  in
  List.mem need
    (needs settings t @ List.concat_map (fun (at : Models_edit.at) -> needs_of at.owner) called)

(* {1 What was typed} *)

let listed_as t = said_of t.listings

let finds line (typed : Models_typed.t) =
  is_named_by ~query:typed.name (service_of line) (model_of line)
  && Models_typed.can_name typed (model_of line)

let typed t line =
  let whole, shorter = Models_typed.readings t.query in
  Option.value ~default:whole (List.find_opt (finds line) (whole :: shorter))

(* The whole name of the model is typed, with or without its maker. *)
let is_named_in_full t line =
  let model = String.lowercase_ascii (model_of line) in
  List.exists
    (fun word -> String.equal word model || String.equal word (without_maker model))
    (Models_words.each_word (String.lowercase_ascii (typed t line).name))

(* A listed line is what the servers said already. To put that together again for
   each line takes seconds in a long list. *)
let known_size t line =
  match line with
  | Offered { offer = { window = Some _ as known; _ }; _ } -> known
  | Listed { model; _ } -> model.window
  | Offered _ | Written _ ->
      Option.bind (listed_as t line) (fun (model : Wire_model_listing.model) -> model.window)

(* Of a model nobody describes, the size typed after its name is its own. *)
let typed_size t line =
  match known_size t line with
  | Some _ -> None
  | None -> Models_typed.tokens (typed t line)

(* The new order is told to read no more than that. One that stands is not: the
   models in it would read less for the sake of the one that is put in. *)
let typed_limit t line =
  match t.purpose, known_size t line with
  | New_order _, Some _ -> Models_typed.tokens (typed t line)
  | New_order _, None | (Change _ | Add _ | Everywhere _ | Describe _), (Some _ | None) ->
      None

let limit typed =
  match List.filter_map Fun.id typed with
  | [] -> None
  | first :: rest -> Some (List.fold_left Int.min first rest)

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
  | Change _ | Add _ | New_order _ | Everywhere _ | Describe _ -> None

(* The efforts it takes, and whether its thinking can be turned off. *)
let local_allowance = function
  | Offered { offer = { unverified_efforts; _ }; _ } -> unverified_efforts
  | Listed _ | Written _ -> None

let said_of_effort = function
  | Offered { offer = { unverified_efforts = Some _; _ }; _ } -> (None, false)
  | Offered { offer = { efforts; thinking_switch; _ }; _ }
  | Listed { model = { efforts; thinking_switch; _ }; _ } ->
      (efforts, thinking_switch)
  | Written { service; _ } -> (service.unknown_model_efforts, false)

let leaves_efforts_open line =
  match (service_of line).kind, said_of_effort line with
  | Api, (None, false) -> true
  | Api, ((Some _ | None), true | Some _, false) | Client, _ -> false

(* What the model takes, as far as somebody says. *)
let taken_manners t line =
  let levels =
    match local_allowance line, listed_as t line with
    | Some _, Some { efforts = Some _ as efforts; thinking_switch; _ } ->
        efforts, thinking_switch
    | (Some _ | None), (Some _ | None) -> said_of_effort line
  in
  let taken =
    match levels with
    | Some (_ :: _ as efforts), (true | false) ->
        List.map (fun effort -> Reasons effort) efforts
    | (Some [] | None), true -> [ Thinks true; Thinks false ]
    | Some [], false -> []
    (* It is not said for every account, so a person who knows can. *)
    | None, false -> List.map (fun effort -> Reasons effort) all_efforts
  in
  let plain = if taken = [] then [] else Up_to_service :: taken in
  match t.purpose with
  | Describe _ -> []
  | Everywhere _ when plain <> [] -> As_each_step_says :: plain
  | Everywhere _ | Change _ | Add _ | New_order _ -> plain

(* With an effort of [none] a step turns the thinking off, also of a model that
   only has the switch for it. *)
let among taken manner =
  if manner = Reasons Effort_none && List.mem (Thinks false) taken then Thinks false
  else manner

let unlisted_manner t line =
  let taken = taken_manners t line in
  match Option.map (fun was -> among taken (manner_of was)) (own t line) with
  | Some ((Reasons _ | Thinks _) as manner) when not (List.mem manner taken) ->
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
  else Say.make ~ko:"사고 모드" ~en:"Thinking"

let manner t line =
  match manners t line with
  | [] -> None
  | first :: _ as taken ->
      let typed = (typed t line).effort in
      let asked =
        among taken (Option.fold ~none:t.manner ~some:(fun effort -> Reasons effort) typed)
      in
      Some (if List.mem asked taken then asked else first)

let keeps_manner t line was =
  manner t line = Some (among (manners t line) (manner_of was))

let manner_lost t line =
  match t.purpose, manner t line with
  | Change { was; _ }, (None | Some Up_to_service) ->
      let taken = manners t line and asked = manner_of was in
      if List.mem (among taken asked) taken then None
      else (
        match asked with
        | Thinks true -> Some (Say.make ~ko:"사고 켬" ~en:"thinking on")
        | As_each_step_says | Up_to_service | Reasons _ | Thinks false ->
            Models_words.manner ~effort:was.effort ~thinking:was.thinking)
  | Change _, Some (As_each_step_says | Reasons _ | Thinks _)
  | (Add _ | New_order _ | Everywhere _ | Describe _), _ ->
      None

let requested_efforts settings t line =
  match manner t line, t.purpose with
  | Some (Reasons level), _ -> [ level ]
  | Some As_each_step_says, Everywhere { service; model } ->
      Models_edit.steps_calling settings ~service ~model
      |> List.filter_map (fun (at : Models_edit.at) -> at.was.effort)
  | Some As_each_step_says, (Change _ | Add _ | New_order _ | Describe _)
  | (Some (Up_to_service | Thinks _) | None), _ ->
      []

let takes_effort t line effort =
  let taken = manners t line in
  List.mem (among taken (Reasons effort)) taken

let takes_what_was_typed t line =
  let typed = typed t line in
  Option.fold ~none:true ~some:(takes_effort t line) typed.effort
  && (Option.is_none typed.size
     || Option.is_some (typed_size t line)
     || Option.is_some (typed_limit t line))

let efforts_to_state settings t line =
  if not (leaves_efforts_open line) then None
  else
    match requested_efforts settings t line with
    | [] -> None
    | requested ->
        let service = (service_of line).name and model = model_of line in
        let existing =
          Models_edit.every_step settings
          |> List.filter_map (fun (_, _, (step : step)) ->
              if Option.is_none step.refusal
                 && String.equal step.spec.service service
                 && String.equal step.spec.model model
              then step.spec.effort
              else None)
        in
        let chosen =
          match t.purpose with
          | New_order { chosen; _ } ->
              List.filter_map
                (fun ({ call; _ } : chosen) ->
                  if String.equal call.spec.service service && String.equal call.spec.model model
                  then call.spec.effort
                  else None)
                chosen
          | Add _ | Change _ | Everywhere _ | Describe _ -> []
        in
        let allowed = Option.value ~default:[] (local_allowance line) @ existing in
        let added = List.filter (fun level -> not (List.mem level allowed)) requested in
        if added = [] || not (List.for_all (takes_effort t line) added) then None
        else Some (List.sort_uniq Stdlib.compare (allowed @ chosen @ requested))

(* {1 The list} *)

(* The services that are called where the model goes. *)
let called_there settings = function
  | Change { was; _ } -> [ was.service ]
  | Everywhere { service; _ } | Describe { service; _ } -> [ service ]
  | Add owner ->
      Models_edit.steps settings owner
      |> Result.fold ~error:(fun _ -> [])
           ~ok:(List.map (fun (step : step) -> step.spec.service))
  | New_order { chosen; _ } ->
      List.map (fun ({ call; _ } : chosen) -> call.spec.service) chosen

let wanted settings t =
  match t.purpose with
  | Describe { service; model } -> Only { service; model }
  | Change _ | Add _ | New_order _ | Everywhere _ ->
      Any
        {
          needs = needs settings t;
          now = present t.purpose;
          leads = t.leads;
          calls = called_there settings t.purpose;
        }

(* A model that is there, and no name that only might be one. *)
let is_known t = function
  | Line (Offered _ | Listed _) -> true
  | Line (Written _ as line) -> is_present t line
  | More _ -> false

(* What the text finds, read with the longest name that finds a model. *)
let found settings t =
  let rec first (typed : Models_typed.t) shorter =
    let is_found = function
      | Line line as item ->
          (not (is_known t item)) || Models_typed.can_name typed (model_of line)
      | More _ -> true
    in
    let found =
      Models_items.items settings (wanted settings t) t.listings ~query:typed.name
      |> List.filter is_found
    in
    match shorter with
    | next :: rest when not (List.exists (is_known t) found) -> first next rest
    | [] | _ :: _ -> (typed, found)
  in
  let whole, shorter = Models_typed.readings t.query in
  first whole shorter

(* The one that was named in full goes before those that only have the words. *)
let passed_over settings t =
  let every =
    List.filter_map
      (function
        | Line line as item when is_known t item && not (takes_what_was_typed t line) ->
            Some line
        | Line _ | More _ -> None)
      (snd (found settings t))
  in
  match List.find_opt (is_named_in_full t) every with
  | Some _ as named -> named
  | None -> List.nth_opt every 0

(* In place of a model that does not take what was typed, nothing else is offered:
   Enter would choose its name on another service, or ask one for more models. When
   it was named in full, that goes for models with a longer name too, and only the
   same model on another service is left. *)
let items settings t =
  let is_offered =
    match passed_over settings t with
    | None -> (function More _ -> true | Line line -> takes_what_was_typed t line)
    | Some passed ->
        let in_full = is_named_in_full t passed in
        (function
        | More _ -> false
        | Line line as item ->
            is_known t item
            && takes_what_was_typed t line
            && ((not in_full) || is_named_in_full t line))
  in
  let typed, found = found settings t in
  let offered = List.filter is_offered found in
  (* With the size already typed, let the person choose the service
     directly, even if an account could also be asked for its list. *)
  if Option.is_some typed.size then
    let lines, more = List.partition (function Line _ -> true | More _ -> false) offered in
    lines @ more
  else offered

let unfit settings t =
  let typed, _ = found settings t in
  Models_items.unfit settings (wanted settings t) t.listings ~query:typed.name

(* The line that asks an account for more stays, and is no model. *)
let finds_nothing settings t =
  let is_model = function Line _ -> true | More _ -> false in
  (not (String.equal (String.trim t.query) ""))
  && unfit settings t = []
  && not (List.exists is_model (items settings t))

let clamp ~last value = Int.max 0 (Int.min last value)

(* Words narrow the list. They authorize a model only by its full name,
   and only when it identifies one model and service. Read the query once,
   even when an account has thousands of offers. *)
let exact_choice t items =
  let whole, shorter = Models_typed.readings t.query in
  let names = List.map (fun (reading : Models_typed.t) -> reading.name) (whole :: shorter) in
  let named line =
    let service = (service_of line).name and model = model_of line in
    let qualified = service ^ " " ^ model in
    if not (List.mem model names || List.mem qualified names) then false
    else
      let name = (typed t line).name in
      String.equal name qualified ||
      (String.equal name model &&
       match line with
       | Offered _ | Listed _ -> true
       | Written _ -> t.leads = Some service || is_present t line)
  in
  let rec find index earlier = function
    | [] -> earlier
    | Line line :: more when named line -> (
        match earlier with
        | Some _ -> None
        | None -> find (index + 1) (Some index) more)
    | (More _ | Line _) :: more -> find (index + 1) earlier more
  in
  find 0 None items

let cursor ~items t =
  match t.focus with
  | First_match -> (
      match items with
      | Line _ :: _ when String.trim t.query = "" -> Some 0
      | [] | More _ :: _ | Line _ :: _ -> exact_choice t items)
  | On_line index -> Some index
  | Finish_order | No_selection | Listing_expired -> None

let under_cursor settings t =
  let items = items settings t in
  Option.bind (cursor ~items t) (fun cursor ->
      List.nth_opt items (clamp ~last:(List.length items - 1) cursor))

let current settings t =
  match under_cursor settings t with
  | Some (Line line) -> Some line
  | Some (More _) | None -> None

(* {1 Whether it reads images} *)

let said_of_images = function
  | Offered { offer; _ } -> offer.takes_images
  | Listed { model; _ } -> model.takes_images
  | Written _ -> None

(* Nobody has to know it. What was said once can only be said otherwise. *)
let images line =
  let known = [ Some true; Some false ] in
  match said_of_images line with None -> None :: known | Some _ -> known

(* {1 Who answers} *)

(* The accounts the step names, which another model of its service keeps. *)
let own_accounts t (service : service) =
  match t.purpose with
  | Change { was; _ } when String.equal was.service service.name -> was.accounts
  | Change _ | Add _ | New_order _ | Everywhere _ | Describe _ -> None

let callers t line =
  match t.purpose with
  | Everywhere _ | Describe _ -> []
  | Change _ | Add _ | New_order _ -> (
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
  | Add _ | New_order _ | Describe _ -> []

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
  | Everywhere _ | Change _ | Add _ | New_order _ | Describe _ -> []

let values settings t line =
  match t.purpose with
  | Everywhere _ when not (leaves_service t line) -> own_values settings t
  | Everywhere _ | Change _ | Add _ | New_order _ | Describe _ -> []

let turn_values t = { t with drops_values = not t.drops_values }

(* {1 Moving} *)

let on settings is_it t =
  let focus =
    match List.find_index is_it (items settings t) with
    | None -> No_selection
    | Some index -> On_line index
  in
  { t with focus }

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

let retire_listings t =
  let purpose, removed =
    match t.purpose with
    | New_order order ->
        let chosen =
          List.filter
            (fun (picked : chosen) -> Models_edit.still_listed None picked.call)
            order.chosen
        in
        (New_order { order with chosen }, List.length chosen <> List.length order.chosen)
    | (Change _ | Add _ | Everywhere _ | Describe _) as purpose -> (purpose, false)
  in
  if removed || t.listings <> [] then
    { t with purpose; listings = []; focus = Listing_expired; question = None; leads = None }
  else t

let follow ~(before : Wire_models.t) ~(after : Wire_models.t) t =
  let changed =
    not (String.equal before.revision after.revision) || Option.is_some (Wire_models.unread after)
  in
  let t = if changed then retire_listings t else t in
  match under_cursor before t with
  | None when t.focus = First_match -> { t with focus = No_selection }
  | None -> t
  | Some (Line (Written _ as line)) when changed && not (is_present t line) ->
      { t with focus = No_selection; question = None }
  | Some (Line line) when t.focus = First_match && String.trim t.query <> "" -> (
      let same = is_model ~service:(service_of line).name ~model:(model_of line) in
      match under_cursor after t with
      | Some item when same item -> t
      | Some _ | None -> { t with focus = No_selection; question = None })
  | Some (Line (Offered _ | Listed _ | Written _) | More _ as item) -> on_same after item t

let nothing_said = { window = ""; tools = None; images = None }

let said_so_far t line =
  let so_far window tools images =
    { window = Option.fold ~none:"" ~some:string_of_int window; tools; images }
  in
  let said =
    match line, listed_as t line with
    | Offered { offer; _ }, listed ->
        let otherwise known read =
          match known with Some _ -> known | None -> Option.bind listed read
        in
        so_far
          (otherwise offer.window (fun model -> model.window))
          (Some offer.takes_tools)
          (otherwise offer.takes_images (fun model -> model.takes_images))
    | Written _, Some model | Listed { model; _ }, (Some _ | None) ->
        so_far model.window model.takes_tools model.takes_images
    | Written _, None -> nothing_said
  in
  match typed_size t line with
  | Some tokens -> { said with window = string_of_int tokens }
  | None -> said

let ask ?(said = nothing_said) t =
  match t.question, t.focus with
  | Some _, _ | None, (No_selection | Finish_order | Listing_expired) -> t
  | None, (On_line _ | First_match) -> { t with question = Some said }

let for_everybody t =
  match t.purpose with
  | New_order { for_everybody; _ } -> for_everybody
  | Change _ | Add _ | Everywhere _ | Describe _ -> false

let has_chosen t =
  match t.purpose with
  | New_order { chosen = _ :: _; _ } -> true
  | New_order { chosen = []; _ } | Change _ | Add _ | Everywhere _ | Describe _ -> false

(* Where nothing is typed, Enter makes the new order of the models it has. The first of
   the list would go into it with them. *)
let on_first t =
  let is_made = has_chosen t && String.equal (String.trim t.query) "" in
  { t with focus = (if is_made then Finish_order else First_match) }

let remaining_order t =
  if t.focus = Listing_expired && has_chosen t then
    Some { t with focus = Finish_order; query = "" }
  else None

let ready t =
  match t.purpose, t.focus with
  | New_order { chosen = first :: next; _ }, Finish_order -> Some (first, next)
  | New_order { chosen = []; _ }, Finish_order
  | (Change _ | Add _ | Everywhere _ | Describe _), Finish_order
  | _, (On_line _ | First_match | No_selection | Listing_expired) -> None

let start settings purpose =
  let t =
    {
      purpose;
      query = "";
      focus = On_line 0;
      manner = Up_to_service;
      accounts = None;
      drops_values = false;
      question = None;
      listings = [];
      leads = None;
    }
  in
  match purpose with
  | Change { was; _ } ->
      on_model settings ~service:was.service ~model:was.model
        { t with manner = manner_of was; accounts = was.accounts }
  | Everywhere { service; model } ->
      on_model settings ~service ~model { t with manner = As_each_step_says }
  | Add _ | New_order _ -> on_first t
  | Describe _ ->
      Option.fold ~none:t
        ~some:(fun line -> ask ~said:(said_so_far t line) t)
        (current settings t)

let suggest settings ~service ({ model; effort } : Wire_model_connections.suggestion) t =
  let manner =
    Option.fold ~none:t.manner ~some:(fun effort -> Reasons effort) effort
  in
  on_model settings ~service ~model { t with manner }

(* While a question about the line is open, nobody sees the list. *)
let move settings by t =
  match t.question with
  | Some _ -> t
  | None ->
      let items = items settings t in
      let last = List.length items - 1 in
      let there = match cursor ~items t with None -> 0 | Some cursor -> cursor + by in
      { t with focus = On_line (clamp ~last there) }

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
      | Some manner -> (
          let t = { t with manner } in
          match typed t line with
          | { effort = None; _ } -> t
          (* The text says no effort any more, or it would say another one. *)
          | { effort = Some _; _ } as typed ->
              on_same settings (Line line)
                { t with query = Models_typed.text { typed with effort = None } }))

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
  | None -> on_first { t with query = t.query ^ text }

let backspace t =
  match t.question with
  | Some question ->
      { t with question = Some { question with window = Models_words.without_last question.window } }
  | None -> (
      match t.query, t.purpose with
      | "", New_order { for_everybody; chosen = _ :: _ as chosen } ->
          let chosen = List.take (List.length chosen - 1) chosen in
          on_first { t with purpose = New_order { for_everybody; chosen } }
      | _, (New_order _ | Change _ | Add _ | Everywhere _ | Describe _) ->
          on_first { t with query = Models_words.without_last t.query })

let turn_tools t =
  match t.question with
  | None -> t
  | Some question ->
      let tools = match question.tools with None | Some false -> true | Some true -> false in
      { t with question = Some { question with tools = Some tools } }

let turn_images settings by t =
  match t.question, current settings t with
  | None, _ | Some _, None -> t
  | Some question, Some line -> (
      match turn by question.images (images line) with
      | None -> t
      | Some images -> { t with question = Some { question with images } })

let stop_asking t = { t with question = None }

(* {1 Models the catalog does not know} *)

(* Stays on the line it is on: what was listed before is above the account. *)
let with_listing settings ~account listing t =
  let now = under_cursor settings t in
  let t = { t with listings = (account, listing) :: List.remove_assoc account t.listings } in
  match now with
  | None when t.focus = First_match -> { t with focus = No_selection }
  | None -> t
  | Some item -> on_same settings item t

let ask_account settings ~(request : Wire_model_listing.request) =
  with_listing settings ~account:request.account (Asked request)

let look_at settings ~service ~(request : Wire_model_listing.request) t =
  ask_account settings ~request { t with leads = Some service }
  |> on settings (is_account request.account)

let awaits (settings : Wire_models.t) ~(request : Wire_model_listing.request) t =
  Option.is_none (Wire_models.unread settings)
  && String.equal request.source_revision settings.revision
  &&
  match List.assoc_opt request.account t.listings with
  | Some (Asked sent) ->
      String.equal sent.listing_id request.listing_id
      && String.equal sent.source_revision request.source_revision
  | Some (Checking_settings _ | Answered _ | Not_answered _) | None -> false

let apply_listing settings ~(request : Wire_model_listing.request) result t =
  let account = request.account in
  let waits =
    Option.fold ~none:false ~some:(is_account account) (under_cursor settings t)
  in
  let listing =
    match result with Ok models -> Answered models | Error why -> Not_answered why
  in
  let t = with_listing settings ~account listing t in
  let is_its = function
    | Line (Listed _ as line) -> List.mem account (found_on t.listings line)
    | Line (Offered _ | Written _) | More _ -> false
  in
  let items = items settings t in
  match List.find_index is_its items with
  | Some index when waits ->
      let focus =
        if String.trim t.query = "" then On_line index
        else
          match exact_choice t items with
          | Some at when Option.fold ~none:false ~some:is_its (List.nth_opt items at) -> On_line at
          | Some _ | None -> No_selection
      in
      { t with focus }
  | Some _ | None -> t

let heard ?(defer = false) settings ~request result t =
  if not (awaits settings ~request t) then t
  else if defer then
    with_listing settings ~account:request.account (Checking_settings (request, result)) t
  else apply_listing settings ~request result t

let confirm_listings (settings : Wire_models.t) t =
  let confirm t = function
    | _, Checking_settings (request, result) ->
        if String.equal request.source_revision settings.revision
           && Option.is_none (Wire_models.unread settings)
        then apply_listing settings ~request result t
        else retire_listings t
    | _, (Asked _ | Answered _ | Not_answered _) -> t
  in
  List.fold_left confirm t t.listings

let lost ~reason t =
  let after = function
    | account, (Asked _ | Checking_settings _) -> (account, Not_answered reason)
    | (_, (Answered _ | Not_answered _)) as listing -> listing
  in
  { t with listings = List.map after t.listings }
