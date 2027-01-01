open Masc_tui_protocol
open Wire_models
open Wire_models_write

type at = { owner : owner; step : int; was : spec }
type direction = Earlier | Later

type listing = Unlisted | Listed_on of string | Retired_listing

type description = {
  max_context : int;
  tools_support : bool option;
  efforts : effort list option;
  images_support : bool option;
  listing : listing;
}

type call = { spec : spec; describe : description option }

type t =
  | Set of setting
  | Add_step of { owner : owner; call : call }
  | Change_step of { at : at; call : call }
  | Drop_values of at
  | Move_step of { at : at; by : direction }
  | Remove_step of at
  | New_order of {
      name : string;
      first : call;
      next : call list;
      limit : int option;
      for_everybody : bool;
    }
  | Limit_order of { order : string; tokens : int option }
  | Remove_order of { order : string; keepers_to : string option }
  | Remove_orders of string list
  | Put_keepers of { keepers : string list; order : string }
  | For_everybody of string
  | Replace_model of {
      service : string;
      model : string;
      with_ : replacement;
      describe : description option;
    }
  | Move_account of { service : string; account : string; by : direction }
  | Keep_aside of { service : string; account : string }
  | Put_in_order of { service : string; account : string }
  | Start_from of { service : string; start : service_start }
  | Leave_default of { job : string; without : (string * string) list }
  | Follow_default of string

type obstacle =
  | Order_missing of string
  | Order_taken of string
  | Job_missing of string
  | Step_missing of at
  | Service_missing of string
  | Account_missing of { service : string; account : string }
  | Listing_changed
  | Settings_moved_on

open Result.Syntax
let some_or error = function Some value -> Ok value | None -> Error error

(* {1 Lists} *)

let without index items = List.filteri (fun i _ -> not (Int.equal i index)) items

let replaced index value items =
  List.mapi (fun i item -> if Int.equal i index then value else item) items

let target index = function Earlier -> index - 1 | Later -> index + 1

(* The item at [index] one place earlier or later. [None] where the list
   ends. *)
let moved index by items =
  let target = target index by in
  match List.nth_opt items index with
  | Some item when target >= 0 && target < List.length items ->
      let rest = without index items in
      Some (List.take target rest @ (item :: List.drop target rest))
  | Some _ | None -> None

(* {1 What a change is made on} *)

let order_named settings name =
  List.find_opt (fun (o : order) -> String.equal o.name name) settings.orders

let job_named settings name =
  some_or (Job_missing name)
    (List.find_opt (fun (j : job) -> String.equal j.name name) settings.jobs)

let own_steps (job : job) =
  match job.steps with Own steps -> steps | Followed _ | No_steps -> []

let steps settings = function
  | In_order name ->
      let* order = some_or (Order_missing name) (order_named settings name) in
      Ok order.steps
  | In_job name ->
      let* job = job_named settings name in
      Ok (own_steps job)
  | In_seat seat ->
      Ok
        (List.concat_map
           (fun (m : media) ->
             if m.seat = seat then Option.to_list m.step else [])
           settings.media)

let step_at settings owner index =
  Option.bind
    (Result.to_option (steps settings owner))
    (fun steps -> List.nth_opt steps index)

let specs settings owner =
  let* steps = steps settings owner in
  Ok (List.map (fun (s : step) -> s.spec) steps)

let every_step (settings : Wire_models.t) =
  let of_ owner steps = List.mapi (fun index (step : step) -> (owner, index, step)) steps in
  List.concat
    [
      List.concat_map (fun (o : order) -> of_ (In_order o.name) o.steps) settings.orders;
      List.concat_map (fun (j : job) -> of_ (In_job j.name) (own_steps j)) settings.jobs;
      List.concat_map
        (fun (m : media) -> of_ (In_seat m.seat) (Option.to_list m.step))
        settings.media;
    ]

let steps_calling settings ~service ~model =
  List.filter_map
    (fun (owner, step, ({ spec = was; _ } : step)) ->
      if String.equal was.service service && String.equal was.model model then
        Some { owner; step; was }
      else None)
    (every_step settings)

(* Its place first, and wherever the same step is now when that place holds
   another. *)
let locate specs (at : at) =
  match List.nth_opt specs at.step with
  | Some spec when equal_spec spec at.was -> Ok at.step
  | Some _ | None ->
      some_or (Step_missing at) (List.find_index (equal_spec at.was) specs)

let place settings (at : at) =
  Result.to_option (Result.bind (specs settings at.owner) (fun specs -> locate specs at))

let number settings (at : at) = 1 + Option.value ~default:at.step (place settings at)

let number_now settings edit owner step =
  match edit with
  | Move_step { at; by } when at.owner = owner -> (
      match place settings at with
      | Some was when Int.equal step (target was by) -> was
      | Some was when Int.equal step was -> target was by
      | Some _ | None -> step)
  | Remove_step at when at.owner = owner -> (
      match place settings at with
      | Some gone when step >= gone -> step + 1
      | Some _ | None -> step)
  | Set _ | Add_step _ | Change_step _ | Drop_values _ | Move_step _ | Remove_step _
  | New_order _ | Limit_order _ | Remove_order _ | Remove_orders _
  | Put_keepers _ | For_everybody _
  | Replace_model _ | Move_account _ | Keep_aside _ | Put_in_order _ | Start_from _
  | Leave_default _ | Follow_default _ ->
      step

let takes_away edit (at : at) =
  let is_it (other : at) = other.owner = at.owner && equal_spec other.was at.was in
  match edit with
  | Change_step { at = other; _ } | Drop_values other | Remove_step other -> is_it other
  | Replace_model { service; model; _ } ->
      String.equal at.was.service service && String.equal at.was.model model
  | Set _ | Add_step _ | Move_step _ | New_order _ | Limit_order _
  | Remove_order _ | Remove_orders _
  | Put_keepers _ | For_everybody _ | Move_account _ | Keep_aside _
  | Put_in_order _ | Start_from _ | Leave_default _ | Follow_default _ ->
      false

let set settings owner specs =
  match owner with
  | In_order order ->
      let max_context =
        Option.bind (order_named settings order) (fun (o : order) ->
            o.context_limit)
      in
      Set_order { order; steps = specs; max_context }
  | In_job job -> Set_job_steps { job; steps = Some specs }
  | In_seat seat ->
      (* A seat holds one step, so the one just added takes it. *)
      Set_media
        { seat; step = List.fold_left (fun _ spec -> Some spec) None specs }

let on_step settings (at : at) edit =
  let* specs = specs settings at.owner in
  let* index = locate specs at in
  match edit index specs with
  | None -> Ok []
  | Some specs -> Ok [ set settings at.owner specs ]

let account_order (s : service) =
  List.filter_map
    (fun (a : account) ->
      let in_order = if s.undecided then a.enabled else Option.is_some a.place in
      if in_order then Some a.name else None)
    s.accounts

let asked (s : service) accounts = Option.value ~default:(account_order s) accounts

let called (s : service) accounts =
  let asked = asked s accounts in
  List.filter_map
    (fun (a : account) -> if a.enabled && List.mem a.name asked then Some a.name else None)
    s.accounts

let service_named settings name =
  List.find_opt (fun (s : service) -> String.equal s.name name) settings.services

let account_number settings ~service ~account =
  Option.bind (service_named settings service) (fun s ->
      List.find_index (String.equal account) (account_order s))
  |> Option.map succ

let on_account settings ~service ~account edit =
  let* s = some_or (Service_missing service) (service_named settings service) in
  if not (List.exists (fun (a : account) -> String.equal a.name account) s.accounts)
  then Error (Account_missing { service; account })
  else
    match edit (account_order s) with
    | None -> Ok []
    | Some accounts -> Ok [ Set_service { service; accounts; start = s.start } ]

(* {1 What has to be said in the same request} *)

let describing ~service ~model = function
  | None -> []
  | Some { max_context; tools_support; efforts; images_support; listing = _ } ->
      [
        Setting
          (Describe_model
             { service; model; max_context; tools_support; efforts; images_support });
      ]

let ordering settings name =
  match service_named settings name with
  | Some s when s.undecided ->
      [
        Set_service
          { service = name; accounts = account_order s; start = s.start };
      ]
  | Some _ | None -> []

let calling settings { spec; describe } =
  describing ~service:spec.service ~model:spec.model describe
  @
  match spec.accounts with
  | Some _ -> []
  | None -> ordering settings spec.service

(* Descriptions in a new order are written to one shared model table.
   Two uses of it must not overwrite each other's allowed levels. *)
let with_shared_efforts calls =
  let for_call ({ spec; describe } as call : call) =
    match describe with
    | None -> call
    | Some description ->
        let levels =
          calls
          |> List.concat_map (fun (other : call) ->
              if String.equal other.spec.service spec.service
                 && String.equal other.spec.model spec.model
              then
                Option.bind other.describe (fun d -> d.efforts)
                |> Option.value ~default:[]
              else [])
          |> List.sort_uniq Stdlib.compare
        in
        (match levels with
         | [] -> call
         | _ :: _ -> { call with describe = Some { description with efforts = Some levels } })
  in
  List.map for_call calls

(* {1 What a job takes over from the default order} *)

(* MASC writes the request of an internal job itself. Of what a step sends along, a
   job takes only which providers a router may go to. The job that checks finished work
   takes all of it. *)
let routing = [ "provider-only"; "provider-ignore" ]
let checks_finished_work = "verifier_exact"

let takes settings ~job (spec : spec) (key, _) =
  match service_named settings spec.service with
  | Some { kind = Api; _ } -> String.equal job checks_finished_work || List.mem key routing
  | Some { kind = Client; _ } | None -> false

(* Each with the values the job does not take. *)
let taken_over settings name ~without =
  let* job = job_named settings name in
  match job.steps with
  | Own _ | No_steps -> Ok []
  | Followed steps ->
      let for_the_job (spec : spec) =
        let request, left = List.partition (takes settings ~job:name spec) spec.request in
        ({ spec with request }, left)
      in
      Ok
        (List.filter_map
           (fun ({ spec; _ } : step) ->
             if List.mem (spec.service, spec.model) without then None
             else Some (for_the_job spec))
           steps)

let left_out settings ~job ~without =
  let add values value = if List.mem value values then values else values @ [ value ] in
  match taken_over settings job ~without with
  | Error _ -> []
  | Ok steps -> List.fold_left add [] (List.concat_map snd steps)

(* {1 The request} *)

let names_order name = Option.equal String.equal (Some name)

(* The default order is followed, not assigned, so a later default takes those
   Keepers along. *)
let assign ~default keepers order =
  match keepers with
  | [] -> []
  | _ :: _ ->
      [ Assign { keepers; order = (if names_order order default then None else Some order) } ]

(* The Keepers that were given an order of their own. *)
let assigned settings keep =
  List.filter_map
    (fun (k : keeper) ->
      if (not k.follows_default) && keep k then Some k.name else None)
    settings.keepers

let set_apart settings = assigned settings (fun _ -> true)

(* The Keepers that follow a default which is not an order. *)
let led_elsewhere settings =
  List.filter_map
    (fun (k : keeper) ->
      if k.follows_default && Option.is_none k.order then Some k.name else None)
    settings.keepers

(* When all that follow such a default move together, the default itself moves:
   they go on following it. *)
let moves_default settings keepers =
  match led_elsewhere settings with
  | [] -> false
  | _ :: _ as followers -> List.for_all (fun name -> List.mem name keepers) followers

let for_everybody settings order =
  Setting (Set_default { order })
  :: assign ~default:(Some order) (set_apart settings) order

let first_order = "main"

let new_order (settings : Wire_models.t) name ~limit ~is_for_everybody steps =
  Set_order { order = name; steps; max_context = limit }
  :: (if is_for_everybody || settings.orders = [] then for_everybody settings name else [])

let plain ~service ({ model; effort } : Wire_model_connections.suggestion) : spec =
  { service; model; effort; thinking = None; accounts = None; request = [] }

let begun_with (settings : Wire_models.t) spec =
  if settings.orders = [] then
    new_order settings first_order ~limit:None ~is_for_everybody:true [ spec ]
  else []

let put_keepers settings keepers order =
  let moves_default = moves_default settings keepers in
  let default = if moves_default then Some order else settings.default_order in
  let is_there (k : keeper) =
    if names_order order default then k.follows_default else names_order order k.order
  in
  let there = List.filter is_there settings.keepers in
  let moving =
    List.filter
      (fun name -> not (List.exists (fun (k : keeper) -> String.equal k.name name) there))
      keepers
  in
  (if moves_default then [ Setting (Set_default { order }) ] else [])
  @ assign ~default moving order

let remove_order settings order keepers_to =
  let was_default = names_order order settings.default_order in
  let moved =
    match keepers_to with
    | None -> []
    | Some target ->
        let default = if was_default then keepers_to else settings.default_order in
        (if was_default then [ Setting (Set_default { order = target }) ] else [])
        @ assign ~default
            (assigned settings (fun k -> names_order order k.order))
            target
  in
  moved
  @ (if names_order order settings.spare_order then [ Setting (Set_spare { order = None }) ]
     else [])
  @ [ Remove_order { order } ]

(* The line may wait behind another save or be retried after a conflict. *)
let listing_after (settings : Wire_models.t option) = function
  | Listed_on revision ->
      (match settings with
       | Some file when Option.is_none (Wire_models.unread file)
                        && String.equal file.revision revision -> Listed_on revision
       | Some _ | None -> Retired_listing)
  | (Unlisted | Retired_listing) as listing -> listing

let valid settings (description : description option) =
  match description with
  | None -> true
  | Some d -> listing_after settings d.listing <> Retired_listing

let check_listing settings description =
  if valid (Some settings) description then Ok () else Error Listing_changed

let still_listed settings (call : call) = valid settings call.describe

let follow settings =
  let update = Option.map (fun (d : description) -> { d with listing = listing_after settings d.listing }) in
  let keep (call : call) = { call with describe = update call.describe } in
  function
  | Add_step step -> Add_step { step with call = keep step.call }
  | Change_step step -> Change_step { step with call = keep step.call }
  | New_order order ->
      New_order { order with first = keep order.first; next = List.map keep order.next }
  | Replace_model model -> Replace_model { model with describe = update model.describe }
  | ( Set _ | Drop_values _ | Move_step _ | Remove_step _ | Limit_order _
    | Remove_order _ | Remove_orders _ | Put_keepers _ | For_everybody _
    | Move_account _ | Keep_aside _ | Put_in_order _ | Start_from _
    | Leave_default _ | Follow_default _ ) as edit -> edit

let changes settings = function
  | Set setting -> Ok [ Setting setting ]
  | Add_step { owner; call } ->
      let* () = check_listing settings call.describe in
      let* specs = specs settings owner in
      Ok (calling settings call @ [ set settings owner (specs @ [ call.spec ]) ])
  | Change_step { at; call } ->
      let* () = check_listing settings call.describe in
      let* saved =
        on_step settings at (fun index specs ->
            Some (replaced index call.spec specs))
      in
      Ok (calling settings call @ saved)
  | Drop_values at ->
      on_step settings at (fun index specs ->
          Some (replaced index { at.was with request = [] } specs))
  | Move_step { at; by } ->
      on_step settings at (fun index specs -> moved index by specs)
  | Remove_step at ->
      on_step settings at (fun index specs -> Some (without index specs))
  | New_order { name; first; next; limit; for_everybody = is_for_everybody } -> (
      match order_named settings name with
      | Some _ -> Error (Order_taken name)
      | None ->
          let* () =
            List.fold_left
              (fun valid (call : call) ->
                 let* () = valid in
                 check_listing settings call.describe)
              (Ok ()) (first :: next)
          in
          let calls = with_shared_efforts (first :: next) in
          let steps = List.map (fun call -> call.spec) calls in
          (* Two models of one service ask the same of it. *)
          let once said change = if List.mem change said then said else said @ [ change ] in
          let said = List.fold_left once [] (List.concat_map (calling settings) calls) in
          Ok (said @ new_order settings name ~limit ~is_for_everybody steps))
  | Limit_order { order; tokens } ->
      let* steps = specs settings (In_order order) in
      Ok [ Set_order { order; steps; max_context = tokens } ]
  | Remove_order { order; keepers_to } ->
      let* _ = some_or (Order_missing order) (order_named settings order) in
      Ok (remove_order settings order keepers_to)
  | Remove_orders orders -> (
      match List.find_opt (fun order -> Option.is_none (order_named settings order)) orders with
      | Some gone -> Error (Order_missing gone)
      | None ->
          (* The last one goes first: taken back, each is written after those that stood
             before it. *)
          Ok (List.concat_map (fun order -> remove_order settings order None) (List.rev orders)))
  | Put_keepers { keepers; order } ->
      let* _ = some_or (Order_missing order) (order_named settings order) in
      Ok (put_keepers settings keepers order)
  | For_everybody order ->
      let* _ = some_or (Order_missing order) (order_named settings order) in
      Ok (for_everybody settings order)
  | Replace_model { service; model; with_; describe } ->
      let* () = check_listing settings describe in
      Ok
        (describing ~service:with_.service ~model:with_.model describe
        @ (if String.equal with_.service service then []
           else ordering settings with_.service)
        @ [ Replace_model { service; model; with_ } ])
  | Move_account { service; account; by } ->
      on_account settings ~service ~account (fun accounts ->
          Option.bind
            (List.find_index (String.equal account) accounts)
            (fun index -> moved index by accounts))
  | Keep_aside { service; account } ->
      on_account settings ~service ~account (fun accounts ->
          Some (List.filter (fun name -> not (String.equal name account)) accounts))
  | Put_in_order { service; account } ->
      on_account settings ~service ~account (fun accounts ->
          if List.mem account accounts then None
          else Some (accounts @ [ account ]))
  | Start_from { service; start } ->
      let* s = some_or (Service_missing service) (service_named settings service) in
      Ok [ Set_service { service; accounts = account_order s; start } ]
  | Leave_default { job; without } -> (
      let* steps = taken_over settings job ~without in
      match steps with
      | [] -> Ok []
      | _ :: _ -> Ok [ Set_job_steps { job; steps = Some (List.map fst steps) } ])
  | Follow_default name -> (
      let* job = job_named settings name in
      match job.steps, job.lacks with
      | Followed _, _ | No_steps, (Some (Output_limit | Model | Able_account) | None) -> Ok []
      | Own _, _ | No_steps, Some Table ->
          Ok [ Set_job_steps { job = name; steps = None } ])

let passing_over settings unable = function
  | Leave_default { job; without } -> (
      let add all one = if List.mem one all then all else all @ [ one ] in
      let fewer = List.fold_left add without unable in
      match taken_over settings job ~without, taken_over settings job ~without:fewer with
      | Ok before, Ok (_ :: _ as after) when List.compare_lengths after before < 0 ->
          Some (Leave_default { job; without = fewer })
      | (Ok _ | Error _), (Ok _ | Error _) -> None)
  | Set _ | Add_step _ | Change_step _ | Drop_values _ | Move_step _ | Remove_step _
  | New_order _ | Limit_order _ | Remove_order _ | Remove_orders _
  | Put_keepers _ | For_everybody _
  | Replace_model _ | Move_account _ | Keep_aside _ | Put_in_order _ | Start_from _
  | Follow_default _ ->
      None

let agreed_to_lose = function
  | Set (Disconnect_account { account = _; with_steps }) -> with_steps
  | Set
      ( Rename_order _ | Set_default _ | Set_spare _ | Set_takes_spare _ | Set_context_cap _
      | Describe_model _ | Forget_model _ | Enable_account _ | Label_account _ | Limit_account _ | Enable_job _
      | Limit_job _ )
  | Add_step _ | Change_step _ | Drop_values _ | Move_step _ | Remove_step _ | New_order _
  | Limit_order _ | Remove_order _ | Remove_orders _
  | Put_keepers _ | For_everybody _ | Replace_model _
  | Move_account _ | Keep_aside _ | Put_in_order _ | Start_from _ | Follow_default _
  | Leave_default _ ->
      []

let afresh = function
  | Leave_default { job; without = _ } -> Leave_default { job; without = [] }
  | Set (Disconnect_account { account; with_steps = _ }) ->
      Set (Disconnect_account { account; with_steps = [] })
  | ( Set
        ( Rename_order _ | Set_default _ | Set_spare _ | Set_takes_spare _ | Set_context_cap _
        | Describe_model _ | Forget_model _ | Enable_account _ | Label_account _
        | Limit_account _ | Enable_job _ | Limit_job _ )
    | Add_step _ | Change_step _ | Drop_values _ | Move_step _ | Remove_step _ | New_order _
    | Limit_order _ | Remove_order _ | Remove_orders _
    | Put_keepers _ | For_everybody _ | Replace_model _
    | Move_account _ | Keep_aside _ | Put_in_order _ | Start_from _ | Follow_default _ ) as
    edit ->
      edit
