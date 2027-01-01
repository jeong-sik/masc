open Masc_tui_protocol
open Wire_models
open Wire_models_write

let order_named (settings : Wire_models.t) name =
  List.find_opt (fun (o : order) -> String.equal o.name name) settings.orders

let service_named (settings : Wire_models.t) name =
  List.find_opt (fun (s : service) -> String.equal s.name name) settings.services

let is_there settings order = Option.is_some (order_named settings order)

let says_of_account (settings : Wire_models.t) name says =
  List.concat_map (fun (s : service) -> s.accounts) settings.services
  |> List.exists (fun (a : account) -> String.equal a.name name && says a)

let says_of_job (settings : Wire_models.t) name says =
  List.exists (fun (j : job) -> String.equal j.name name && says j) settings.jobs

(* What a person wrote down of a model. *)
let description settings ~service ~model =
  Option.bind (service_named settings service) (fun (s : service) ->
      List.find_opt
        (fun (o : offer) -> o.described && String.equal o.model model)
        s.offers)

let setting (settings : Wire_models.t) = function
  | Rename_order { order; name } ->
      is_there settings name && not (is_there settings order)
  | Set_default { order } -> settings.default_order = Some order
  | Set_spare { order } -> settings.spare_order = order
  | Set_takes_spare { order; takes_spare } ->
      Option.fold ~none:false
        ~some:(fun (o : order) -> Bool.equal o.takes_spare takes_spare)
        (order_named settings order)
  | Set_context_cap { tokens } -> settings.context_cap = tokens
  | Describe_model { service; model; max_context; tools_support; efforts; images_support }
    -> (
      match description settings ~service ~model with
      | None -> false
      | Some offer ->
          offer.window = Some max_context
          && Option.fold ~none:true ~some:(Bool.equal offer.takes_tools) tools_support
          && (Option.is_none efforts ||
              (match offer.unverified_efforts with
               | Some _ as local -> local = efforts
               | None -> offer.efforts = efforts))
          && (Option.is_none images_support || offer.takes_images = images_support))
  | Forget_model { service; model } ->
      Option.is_none (description settings ~service ~model)
  | Enable_account { account; enabled } ->
      says_of_account settings account (fun a -> Bool.equal a.enabled enabled)
  | Label_account { account; label } ->
      says_of_account settings account (fun a -> String.equal a.label label)
  | Limit_account { account; max_concurrent } ->
      says_of_account settings account (fun a -> a.max_concurrent = max_concurrent)
  | Disconnect_account { account; with_steps = _ } ->
      not (says_of_account settings account (fun _ -> true))
  | Enable_job { job; enabled } ->
      says_of_job settings job (fun j -> Bool.equal j.enabled enabled)
  | Limit_job { job; max_output_tokens } ->
      says_of_job settings job (fun j -> j.max_output_tokens = max_output_tokens)

let steps_are settings owner specs =
  match Models_edit.steps settings owner with
  | Ok steps -> List.equal equal_spec (List.map (fun (s : step) -> s.spec) steps) specs
  | Error _ -> false

let is_replaced settings ~service ~model (with_ : replacement) =
  let says kept now =
    match kept with Keep -> true | Clear -> now = None | Put value -> now = Some value
  in
  let as_asked ({ was; _ } : Models_edit.at) =
    says with_.effort was.effort
    && says with_.thinking was.thinking
    && ((not with_.drops_request) || was.request = [])
  in
  let is_the_same = String.equal with_.service service && String.equal with_.model model in
  match
    Models_edit.steps_calling settings ~service:with_.service ~model:with_.model
  with
  | [] -> false
  | _ :: _ as steps ->
      List.for_all as_asked steps
      && (is_the_same || Models_edit.steps_calling settings ~service ~model = [])

let holds (settings : Wire_models.t) = function
  | Setting change -> setting settings change
  | Set_order { order; steps; max_context } ->
      steps_are settings (In_order order) steps
      && Option.bind (order_named settings order) (fun (o : order) -> o.context_limit)
         = max_context
  | Remove_order { order } -> not (is_there settings order)
  | Assign { keepers; order } ->
      let goes_there (k : keeper) =
        match order with
        | None -> k.follows_default
        | Some _ -> (not k.follows_default) && k.order = order
      in
      settings.keepers
      |> List.filter (fun (k : keeper) -> List.mem k.name keepers)
      |> List.for_all goes_there
  | Replace_model { service; model; with_ } -> is_replaced settings ~service ~model with_
  | Set_service { service; accounts; start } -> (
      match service_named settings service with
      | None -> false
      | Some s ->
          (not s.undecided) && s.start = start && Models_edit.account_order s = accounts)
  | Set_job_steps { job; steps = Some specs } -> steps_are settings (In_job job) specs
  | Set_job_steps { job; steps = None } ->
      says_of_job settings job (fun j ->
          match j.steps, j.lacks with
          | Own _, _ | No_steps, Some Table -> false
          | Followed _, _ | No_steps, (Some (Output_limit | Model | Able_account) | None) ->
              true)
  | Set_media { seat; step } -> steps_are settings (In_seat seat) (Option.to_list step)
