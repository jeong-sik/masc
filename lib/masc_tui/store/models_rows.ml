open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Wire_models_answer

type apart = No_model | Outside_orders

type t =
  | Without_order of apart
  | Order of string
  | Step of Models_edit.at
  | Unused_orders
  | Context_cap
  | Service of string
  | Account of { service : string; account : string }
  | Described of { service : string; model : string }
  | Off_services

let equal (a : t) (b : t) = a = b

type section = Orders | Accounts

let section = function
  | Without_order _ | Order _ | Step _ | Unused_orders | Context_cap -> Orders
  | Service _ | Account _ | Described _ | Off_services -> Accounts

type folds = { unused : bool; off : bool }

let folded = { unused = false; off = false }

type orders = { used : order list; unused : order list }

let walkers (settings : Wire_models.t) name =
  List.filter
    (fun (k : keeper) -> Option.equal String.equal k.order (Some name))
    settings.keepers

let without_order (settings : Wire_models.t) apart =
  let is_it (k : keeper) =
    Option.is_none k.order
    && match apart with No_model -> not k.outside_orders | Outside_orders -> k.outside_orders
  in
  List.filter is_it settings.keepers

let comes_to name (k : keeper) =
  match k.next with
  | Some ({ order; _ } as next) when String.equal order name -> Some next
  | Some _ | None -> None

let is_awaited (settings : Wire_models.t) name =
  walkers settings name <> []
  || List.exists (fun k -> Option.is_some (comes_to name k)) settings.keepers

type halt = Not_read_yet | Not_accepted of string

let halt (settings : Wire_models.t) =
  match settings.file with
  | Running | Unread { is_running = true; _ } -> None
  | (Unread { is_running = false; _ } | Rejected _) when Models_edit.answers_everybody settings
    ->
      None
  | Unread { is_running = false; _ } -> Some Not_read_yet
  | Rejected why -> Some (Not_accepted why)

let answers_in (settings : Wire_models.t) (order : order) : position option =
  let from_another =
    if Option.is_none order.answers_now || walkers settings order.name <> [] then None
    else List.find_map (comes_to order.name) settings.keepers
  in
  match from_another with
  | None -> order.answers_now
  | Some { step; account; runtime_id; _ } -> Some { step; account; runtime_id }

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

let steps owner =
  List.mapi (fun step (s : step) -> Step { owner; step; was = s.spec })

let is_off (s : service) = List.for_all (fun (a : account) -> not a.enabled) s.accounts

let takes_turns (s : service) =
  List.length (List.filter (fun (a : account) -> Option.is_some a.place) s.accounts) > 1

let of_service (s : service) =
  let starts = if s.undecided || takes_turns s then [ Service s.name ] else [] in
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
  let of_apart apart =
    if without_order settings apart = [] then None else Some (Without_order apart)
  in
  let orders = orders settings in
  let services_off, services = List.partition is_off settings.services in
  List.concat
    [
      [ Context_cap ];
      List.concat_map of_order orders.used;
      List.filter_map of_apart [ No_model; Outside_orders ];
      fold Unused_orders ~is_open:unused of_order orders.unused;
      List.concat_map of_service services;
      fold Off_services ~is_open:off of_service services_off;
    ]

(* Without an account there is nothing to change yet. *)
let list folds (settings : Wire_models.t) =
  match settings.services with [] -> [] | _ :: _ -> every folds settings

let first part rows =
  List.find_index (fun row -> section row = part && not (equal row Context_cap)) rows

(* {1 Finding a line} *)

let step = function
  | Step at -> Some at
  | Without_order _ | Order _ | Unused_orders | Context_cap | Service _ | Account _
  | Described _ | Off_services ->
      None

(* How hard the model thinks and what is sent along can change meanwhile. *)
let calls_the_same (a : Models_edit.at) (b : Models_edit.at) =
  a.owner = b.owner
  && String.equal a.was.service b.was.service
  && String.equal a.was.model b.was.model
  && Option.equal (List.equal String.equal) a.was.accounts b.was.accounts

(* Of several, the one that says the same, and then the nearest. One that stood
   beside it [before] is another step, however alike the two are. *)
let same_step ~before rows (at : Models_edit.at) =
  let distance (other : Models_edit.at) =
    (not (equal_spec other.was at.was), Int.abs (other.step - at.step))
  in
  let steps_before = List.filter_map step before in
  let stood_beside (other : Models_edit.at) =
    (not (equal_spec other.was at.was))
    && List.exists
         (fun (old : Models_edit.at) ->
           old.owner = other.owner && equal_spec old.was other.was)
         steps_before
  in
  List.filter_map step rows
  |> List.filter (fun other -> calls_the_same at other && not (stood_beside other))
  |> List.fold_left
       (fun nearest other ->
         match nearest with
         | Some best when distance best <= distance other -> nearest
         | Some _ | None -> Some other)
       None

type spot = Line of t | Number of { owner : owner; step : int }

let at_spot ?(before = []) rows = function
  | Line (Step at) -> Option.map (fun at -> Step at) (same_step ~before rows at)
  | Line
      (( Without_order _ | Order _ | Unused_orders | Context_cap | Service _ | Account _
       | Described _ | Off_services ) as row) ->
      List.find_opt (equal row) rows
  | Number { owner; step = number } ->
      let has_the_number row =
        match step row with
        | Some at -> at.owner = owner && Int.equal at.step number
        | None -> false
      in
      List.find_opt has_the_number rows

let owner_of = function
  | Step { owner; _ } -> Some owner
  | Without_order _ | Order _ | Unused_orders | Context_cap | Service _ | Account _
  | Described _ | Off_services ->
      None

let nearest rows spot =
  match at_spot rows spot, spot with
  | (Some _ as row), (Line _ | Number _) -> row
  | None, Line _ -> None
  | None, Number { owner; step = _ } ->
      List.fold_left
        (fun last row -> if owner_of row = Some owner then Some row else last)
        None rows

(* One that names no step is about all of them. *)
let of_place : place -> spot option = function
  | { owner = None; step = _ } -> None
  | { owner = Some owner; step = Some step } -> Some (Number { owner; step })
  | { owner = Some (In_order name); step = None } -> Some (Line (Order name))

let of_refusal = function
  | Unknown_service { place; _ }
  | Unknown_window { place; _ }
  | Effort_not_taken { place; _ }
  | Window_too_small { place; _ }
  | Request_refused { place; _ }
  | Nobody_answers { place } ->
      of_place place
  | Accounts_undecided { service; _ } -> Some (Line (Service service))
  | Order_in_use { order; _ } | Order_exists { order } | Order_absent { order } ->
      Some (Line (Order order))
  | Model_in_use { service; model; _ } -> Some (Line (Described { service; model }))
  (* A new name has no line yet, and the one it is too close to needs no change. *)
  | Differs_only_in_case _ | Invalid _ -> None

let of_edit settings : Models_edit.t -> spot option = function
  | Add_step { owner; _ } -> (
      match Models_edit.steps settings owner with
      | Ok (_ :: _ as steps) -> Some (Number { owner; step = List.length steps - 1 })
      | Ok [] | Error _ -> None)
  | New_order { name; _ } | Set (Rename_order { name; _ }) -> Some (Line (Order name))
  | Set
      ( Set_default _ | Set_spare _ | Set_context_cap _ | Describe_model _
      | Forget_model _ | Enable_account _ | Label_account _ | Limit_account _ )
  | Change_step _ | Drop_values _ | Move_step _ | Remove_step _ | Limit_order _
  | Remove_order _ | Put_keepers _ | For_everybody _ | Replace_model _ | Move_account _
  | Keep_aside _ | Put_in_order _ | Start_from _ ->
      None
