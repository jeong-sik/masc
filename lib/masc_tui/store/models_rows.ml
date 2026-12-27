open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Wire_models_answer

type t =
  | Without_order
  | Order of string
  | Step of Models_edit.at
  | Empty_seat of media_seat
  | Unused_orders
  | Context_cap
  | Service of string
  | Account of { service : string; account : string }
  | Described of { service : string; model : string }
  | Off_services
  | Job of string
  | Follows_default of string
  | Quiet_jobs

let equal (a : t) (b : t) = a = b

type section = Orders | Accounts | Jobs

let section = function
  | Without_order | Order _ | Unused_orders | Context_cap
  | Step { owner = In_order _; _ } ->
      Orders
  | Service _ | Account _ | Described _ | Off_services -> Accounts
  | Job _ | Follows_default _ | Step { owner = In_job _ | In_seat _; _ } | Empty_seat _
  | Quiet_jobs ->
      Jobs

type folds = { unused : bool; off : bool; quiet : bool }

let folded = { unused = false; off = false; quiet = false }

type orders = { used : order list; unused : order list }

let walkers (settings : Wire_models.t) name =
  List.filter
    (fun (k : keeper) -> Option.equal String.equal k.order (Some name))
    settings.keepers

let names_order name (patch : patch) = List.exists (String.equal name) patch.orders

let patches (settings : Wire_models.t) name =
  let is_default = Option.equal String.equal settings.default_order (Some name) in
  List.filter
    (fun (patch : patch) -> names_order name patch || (is_default && patch.follows_default))
    settings.patches

let patches_naming (settings : Wire_models.t) name =
  List.filter_map
    (fun (patch : patch) -> if names_order name patch then Some patch.name else None)
    settings.patches

let patches_astray (settings : Wire_models.t) =
  let is_there name =
    List.exists (fun (o : order) -> String.equal o.name name) settings.orders
  in
  List.filter_map
    (fun (patch : patch) ->
      if List.for_all is_there patch.orders then None else Some patch.name)
    settings.patches

let without_order (settings : Wire_models.t) =
  List.filter (fun (k : keeper) -> Option.is_none k.order) settings.keepers

let comes_to name (k : keeper) =
  match k.next with
  | Some ({ order; _ } as next) when String.equal order name -> Some next
  | Some _ | None -> None

let is_awaited (settings : Wire_models.t) name =
  walkers settings name <> []
  || List.exists (fun k -> Option.is_some (comes_to name k)) settings.keepers

type halt = Not_read_yet | Not_accepted of string | No_model

let halt (settings : Wire_models.t) =
  match settings.file with
  | Running | Unread { is_running = true; _ } -> None
  | Unread { is_running = false; _ } -> Some Not_read_yet
  | Rejected why -> Some (Not_accepted why)
  | No_model_yet -> Some No_model

let answers_in (settings : Wire_models.t) (order : order) : position option =
  let from_another =
    if Option.is_none order.answers_now || walkers settings order.name <> [] then None
    else List.find_map (comes_to order.name) settings.keepers
  in
  match from_another with
  | None -> order.answers_now
  | Some { step; account; runtime_id; _ } -> Some { step; account; runtime_id }

let follows_default (j : job) =
  match j.steps with Followed _ -> true | Own _ | No_steps -> false

let goes_by_default (j : job) =
  match j.steps, j.lacks with
  | Followed _, _ | No_steps, Some Model -> j.enabled
  | Own _, _ | No_steps, (Some (Output_limit | Able_account | Table) | None) -> false

let go_by_default (settings : Wire_models.t) = List.filter goes_by_default settings.jobs

let followers (settings : Wire_models.t) name =
  if Option.equal String.equal settings.default_order (Some name) then
    go_by_default settings
  else []

type work = Internal of job | Image_seat of media
type jobs = { waiting : job list; asking : work list; quiet : work list }

let is_away ({ step; answers_now; seat = _ } : media) =
  Option.is_some step && Option.is_none answers_now

let is_undone = function
  | Internal { enabled; lacks; answers_now; _ } ->
      enabled && (Option.is_some lacks || Option.is_none answers_now)
  | Image_seat media -> is_away media && Option.is_none media.picked

let is_unfilled (settings : Wire_models.t) ({ seat; step; picked; answers_now = _ } : media) =
  match seat, step, picked with
  | Reads_images, None, None -> settings.orders <> [] && Option.is_none (halt settings)
  | Reads_images, (None | Some _), (None | Some _) | Makes_images, _, _ -> false

let default_answers (settings : Wire_models.t) =
  List.exists
    (fun (o : order) ->
      Option.equal String.equal settings.default_order (Some o.name)
      && Option.is_some o.answers_now)
    settings.orders

(* Whatever helps the default order helps the job, and there is nothing to do about
   the job itself. *)
let only_waits settings (job : job) =
  is_undone (Internal job) && follows_default job && Option.is_none job.lacks
  && not (default_answers settings)

let with_the_default (settings : Wire_models.t) =
  List.filter (only_waits settings) settings.jobs

let asks settings work =
  let waits =
    match work with Internal job -> only_waits settings job | Image_seat _ -> false
  in
  (is_undone work && not waits)
  ||
  match work with
  | Internal job ->
      job.enabled
      && List.exists
           (fun (s : step) -> Option.is_some s.refusal)
           (Models_edit.own_steps job)
  | Image_seat media -> is_away media || is_unfilled settings media

let all_run (settings : Wire_models.t) =
  let is_empty media = is_undone (Image_seat media) || is_unfilled settings media in
  Option.is_none (halt settings)
  && List.exists (fun (j : job) -> j.enabled) settings.jobs
  && (not (List.exists (fun job -> is_undone (Internal job)) settings.jobs))
  && not (List.exists is_empty settings.media)

let jobs (settings : Wire_models.t) =
  let waits (j : job) =
    match j.steps, j.lacks with
    (* The first order brings one without a table no model. *)
    | Own _, _ | Followed _, _ | No_steps, Some Table -> false
    | No_steps, (Some (Output_limit | Model | Able_account) | None) ->
        j.enabled && settings.orders = []
  in
  let waiting, shown = List.partition waits settings.jobs in
  let asking, quiet =
    List.partition (asks settings)
      (List.map (fun job -> Internal job) shown
      @ List.map (fun media -> Image_seat media) settings.media)
  in
  { waiting; asking; quiet }

let order_groups (settings : Wire_models.t) =
  let named which (o : order) = Option.equal String.equal which (Some o.name) in
  let default, others = List.partition (named settings.default_order) settings.orders in
  let spare, others = List.partition (named settings.spare_order) others in
  default, others, spare

let in_shown_order settings =
  let default, others, spare = order_groups settings in
  default @ others @ spare

let orders settings =
  let default, others, spare = order_groups settings in
  let used, unused =
    List.partition
      (fun (o : order) -> walkers settings o.name <> [] || patches settings o.name <> [])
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

let list { unused; off; quiet } (settings : Wire_models.t) =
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
  let of_seat ({ seat; step; answers_now = _ } : media) =
    match step with
    | None -> Empty_seat seat
    | Some (only : step) -> Step { owner = In_seat seat; step = 0; was = only.spec }
  in
  let of_work = function
    | Internal job -> of_job job
    | Image_seat media -> [ of_seat media ]
  in
  let orders = orders settings in
  let jobs = jobs settings in
  let services_off, services = List.partition is_off settings.services in
  List.concat
    [
      [ Context_cap ];
      List.concat_map of_order orders.used;
      (if without_order settings = [] then [] else [ Without_order ]);
      fold Unused_orders ~is_open:unused of_order orders.unused;
      List.concat_map of_service services;
      fold Off_services ~is_open:off of_service services_off;
      List.concat_map of_work jobs.asking;
      fold Quiet_jobs ~is_open:quiet of_work jobs.quiet;
    ]

let first part rows =
  List.find_index (fun row -> section row = part && not (equal row Context_cap)) rows

(* {1 Finding a line} *)

let step = function
  | Step at -> Some at
  | Without_order | Order _ | Empty_seat _ | Unused_orders | Context_cap | Service _
  | Account _ | Described _ | Off_services | Job _ | Follows_default _ | Quiet_jobs ->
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
      (( Without_order | Order _ | Empty_seat _ | Unused_orders | Context_cap | Service _
       | Account _ | Described _ | Off_services | Job _ | Follows_default _ | Quiet_jobs )
       as row) ->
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
  | Order name -> Some (In_order name)
  | Empty_seat seat -> Some (In_seat seat)
  | Job job | Follows_default job -> Some (In_job job)
  | Without_order | Unused_orders | Context_cap | Service _ | Account _ | Described _
  | Off_services | Quiet_jobs ->
      None

let nearest rows spot =
  match at_spot rows spot, spot with
  | (Some _ as row), (Line _ | Number _) -> row
  | None, Line _ -> None
  | None, Number { owner; step = _ } ->
      List.fold_left
        (fun last row -> if owner_of row = Some owner then Some row else last)
        None rows

(* One that names no step is about all of them. An image seat holds only one. *)
let of_place : place -> spot option = function
  | { owner = None; step = _ } -> None
  | { owner = Some owner; step = Some step } -> Some (Number { owner; step })
  | { owner = Some (In_order name); step = None } -> Some (Line (Order name))
  | { owner = Some (In_job name); step = None } -> Some (Line (Job name))
  | { owner = Some (In_seat _ as owner); step = None } -> Some (Number { owner; step = 0 })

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
  | Accounts_undecided { service; _ } -> Some (Line (Service service))
  | Order_in_use { order; _ } | Order_exists { order } | Order_absent { order } ->
      Some (Line (Order order))
  | Model_in_use { service; model; _ } -> Some (Line (Described { service; model }))
  | Limit_missing { job } -> Some (Line (Job job))
  | Count_missing { account } | Deadline_missing { account } | Already_connected { account }
    ->
      Option.map
        (fun ((s : service), _) -> Line (Account { service = s.name; account }))
        (Models_words.account_named settings account)
  (* A new name has no line yet, and the one it is too close to needs no change. *)
  | Differs_only_in_case _ | Login_not_finished | Not_on_this_computer _ | Not_a_key
  | Key_refused | Not_a_model_server _ | Invalid _ ->
      None

let of_edit settings : Models_edit.t -> spot option = function
  | Add_step { owner; _ } -> (
      match Models_edit.steps settings owner with
      | Ok (_ :: _ as steps) -> Some (Number { owner; step = List.length steps - 1 })
      | Ok [] | Error _ -> None)
  | New_order { name; _ } | Set (Rename_order { name; _ }) -> Some (Line (Order name))
  | Leave_default { job; _ } -> Some (Number { owner = In_job job; step = 0 })
  | Set
      ( Set_default _ | Set_spare _ | Set_context_cap _ | Describe_model _
      | Forget_model _ | Enable_account _ | Label_account _ | Limit_account _
      | Disconnect_account _ | Enable_job _ | Limit_job _ )
  | Change_step _ | Drop_values _ | Move_step _ | Remove_step _ | Limit_order _
  | Remove_order _ | Remove_orders _
  | Put_keepers _ | For_everybody _ | Replace_model _ | Move_account _
  | Keep_aside _ | Put_in_order _ | Start_from _ | Follow_default _ ->
      None
