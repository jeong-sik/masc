open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Wire_models_answer

type t =
  | Without_order
  | Order of string
  | Step of { owner : owner; step : int }
  | Empty_seat of media_seat
  | Unused_orders
  | Context_cap
  | Service of string
  | Account of { service : string; account : string }
  | Described of { service : string; model : string }
  | Off_services
  | Job of string
  | Follows_default of string

let equal (a : t) (b : t) = a = b

type section = Orders | Accounts | Jobs

let section = function
  | Without_order | Order _ | Unused_orders | Context_cap
  | Step { owner = In_order _; _ } ->
      Orders
  | Service _ | Account _ | Described _ | Off_services -> Accounts
  | Job _ | Follows_default _ | Step { owner = In_job _ | In_seat _; _ } | Empty_seat _ ->
      Jobs

type folds = { unused : bool; off : bool }

let folded = { unused = false; off = false }

type orders = { used : order list; unused : order list }

let walkers (settings : Wire_models.t) name =
  List.filter
    (fun (k : keeper) -> Option.equal String.equal k.order (Some name))
    settings.keepers

let without_order (settings : Wire_models.t) =
  List.filter (fun (k : keeper) -> Option.is_none k.order) settings.keepers

let follows_default (j : job) =
  match j.steps with Followed _ -> true | Own _ | No_steps -> false

let goes_by_default (j : job) =
  match j.steps, j.lacks with
  | Followed _, _ | No_steps, Some Model -> j.enabled
  | Own _, _ | No_steps, (Some (Output_limit | Able_account) | None) -> false

let go_by_default (settings : Wire_models.t) = List.filter goes_by_default settings.jobs

let followers (settings : Wire_models.t) name =
  if Option.equal String.equal settings.default_order (Some name) then
    go_by_default settings
  else []

type jobs = { waiting : job list; shown : job list }

let jobs (settings : Wire_models.t) =
  let waits (j : job) =
    match j.steps with No_steps -> j.enabled | Own _ | Followed _ -> false
  in
  match settings.orders with
  | [] ->
      let waiting, shown = List.partition waits settings.jobs in
      { waiting; shown }
  | _ :: _ -> { waiting = []; shown = settings.jobs }

let orders (settings : Wire_models.t) =
  let named which (o : order) = Option.equal String.equal which (Some o.name) in
  let default, others = List.partition (named settings.default_order) settings.orders in
  let spare, others = List.partition (named settings.spare_order) others in
  let used, unused =
    List.partition
      (fun (o : order) ->
        walkers settings o.name <> [] || o.fusion_seats <> [])
      others
  in
  { used = default @ used @ spare; unused }

let steps owner = List.mapi (fun step (_ : step) -> Step { owner; step })

let is_off (s : service) = List.for_all (fun (a : account) -> not a.enabled) s.accounts

let of_service (s : service) =
  let in_order = List.filter (fun (a : account) -> Option.is_some a.place) s.accounts in
  let starts =
    if s.undecided || List.length in_order > 1 then [ Service s.name ] else []
  in
  let accounts =
    List.map (fun (a : account) -> Account { service = s.name; account = a.name }) s.accounts
  in
  let described =
    List.filter_map
      (fun (o : offer) ->
        if o.described then Some (Described { service = s.name; model = o.model })
        else None)
      s.offers
  in
  starts @ accounts @ described

(* The line that folds, and what it folds when that is open. *)
let fold line ~is_open rows = function
  | [] -> []
  | _ :: _ as items -> line :: (if is_open then List.concat_map rows items else [])

let every { unused; off } (settings : Wire_models.t) =
  let of_order (o : order) = Order o.name :: steps (In_order o.name) o.steps in
  let of_job (j : job) =
    let below =
      match j with
      | { enabled = false; _ } | { steps = No_steps; _ } -> []
      | { steps = Own own; name; _ } -> steps (In_job name) own
      | { steps = Followed _; name; _ } -> [ Follows_default name ]
    in
    Job j.name :: below
  in
  let of_seat ({ seat; step } : media) =
    match step with
    | None -> Empty_seat seat
    | Some _ -> Step { owner = In_seat seat; step = 0 }
  in
  let orders = orders settings in
  let services_off, services = List.partition is_off settings.services in
  List.concat
    [
      [ Context_cap ];
      List.concat_map of_order orders.used;
      (if without_order settings = [] then [] else [ Without_order ]);
      fold Unused_orders ~is_open:unused of_order orders.unused;
      List.concat_map of_service services;
      fold Off_services ~is_open:off of_service services_off;
      List.concat_map of_job (jobs settings).shown;
      List.map of_seat settings.media;
    ]

(* Without an account there is nothing to change yet. *)
let list folds (settings : Wire_models.t) =
  match settings.services with [] -> [] | _ :: _ -> every folds settings

let first part rows =
  List.find_index (fun row -> section row = part && not (equal row Context_cap)) rows

(* One that names no step is about all of them. An image seat holds only one. *)
let of_place : place -> t option = function
  | { owner = None; step = _ } -> None
  | { owner = Some owner; step = Some step } -> Some (Step { owner; step })
  | { owner = Some (In_order name); step = None } -> Some (Order name)
  | { owner = Some (In_job name); step = None } -> Some (Job name)
  | { owner = Some (In_seat _ as owner); step = None } -> Some (Step { owner; step = 0 })

let of_refusal settings = function
  | Unknown_service { place; _ }
  | Unknown_window { place; _ }
  | Effort_not_taken { place; _ }
  | Window_too_small { place; _ }
  | Request_refused { place; _ }
  | Nobody_answers { place }
  | Answer_form_unstated { place; _ }
  | Service_does_no_jobs { place; _ }
  | Cannot_judge { place; _ }
  | Reads_no_images { place; _ }
  | Makes_no_images { place; _ } ->
      of_place place
  | Accounts_undecided { service; _ } -> Some (Service service)
  | Order_in_use { order; _ } | Order_exists { order } | Order_absent { order } ->
      Some (Order order)
  | Model_in_use { service; model; _ } -> Some (Described { service; model })
  | Limit_missing { job } -> Some (Job job)
  | Count_missing { account } | Deadline_missing { account } | Already_connected { account }
    ->
      Option.map
        (fun ((s : service), _) -> Account { service = s.name; account })
        (Models_words.account_named settings account)
  | Login_not_finished | Not_on_this_computer _ | Not_a_key | Key_refused
  | Not_a_model_server _ | Invalid _ ->
      None

let of_edit settings : Models_edit.t -> t option = function
  | Add_step { owner; _ } -> (
      match Models_edit.steps settings owner with
      | Ok (_ :: _ as steps) -> Some (Step { owner; step = List.length steps - 1 })
      | Ok [] | Error _ -> None)
  | Move_step { at; _ } ->
      Option.map
        (fun step -> Step { owner = at.owner; step })
        (Models_edit.place settings at)
  | New_order { name; _ } | Set (Rename_order { name; _ }) ->
      Some (Order name)
  | Leave_default { job; _ } -> Some (Step { owner = In_job job; step = 0 })
  | Set
      ( Set_default _ | Set_spare _ | Set_context_cap _ | Describe_model _
      | Forget_model _ | Enable_account _ | Label_account _ | Limit_account _
      | Disconnect_account _ | Enable_job _ | Limit_job _ )
  | Change_step _ | Drop_values _ | Remove_step _ | Limit_order _ | Remove_order _
  | Put_keepers _
  | For_everybody _ | Replace_model _ | Move_account _ | Keep_aside _
  | Put_in_order _ | Start_from _ | Follow_default _ ->
      None

let owner_of = function
  | Step { owner; _ } -> Some owner
  | Order name -> Some (In_order name)
  | Empty_seat seat -> Some (In_seat seat)
  | Job job | Follows_default job -> Some (In_job job)
  | Without_order | Unused_orders | Context_cap | Service _ | Account _ | Described _
  | Off_services ->
      None

let nearest rows row =
  if List.exists (equal row) rows then Some row
  else
    match owner_of row with
    | None -> None
    | Some owner ->
        List.fold_left
          (fun last row -> if owner_of row = Some owner then Some row else last)
          None rows

let step settings = function
  | Step { owner; step } ->
      Option.map
        (fun (s : step) : Models_edit.at -> { owner; step; was = s.spec })
        (Models_edit.step_at settings owner step)
  | Without_order | Order _ | Empty_seat _ | Unused_orders | Context_cap | Service _
  | Account _ | Described _ | Off_services | Job _ | Follows_default _ ->
      None
