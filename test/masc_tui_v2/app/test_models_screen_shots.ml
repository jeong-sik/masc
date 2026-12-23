(* Prints the Models screen for people to look at. It plays the keys of each
   scene over made-up settings and answers the requests as the server would.
   It checks nothing and does not go to main. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_screens_core
open Masc_tui_screens_domain
open Wire_models
open Wire_models_write
module Fixture = Tui_models_fixture
module Standing = Wire_runtime_standing

(* {1 The settings a save leaves} *)

let every_step (s : Wire_models.t) =
  List.map (fun (_, _, (step : step)) -> step) (Models_edit.every_step s)

(* A step as the server shows it. One it refused before is refused again while
   it says the same. *)
let step_of (s : Wire_models.t) (spec : spec) : step =
  let service = List.find (fun (x : service) -> String.equal x.name spec.service) s.services in
  let refusal =
    List.find_map
      (fun (old : step) -> if equal_spec old.spec spec then old.refusal else None)
      (every_step s)
  in
  let is_called (a : account) =
    match spec.accounts with
    | Some names -> List.exists (String.equal a.name) names
    | None -> Option.is_some a.place
  in
  let window =
    List.find_map
      (fun (o : offer) -> if String.equal o.model spec.model then o.window else None)
      service.offers
  in
  let called = List.filter is_called service.accounts in
  let is_on (a : account) = a.enabled in
  let call (a : account) : call =
    {
      account = a.name;
      runtime_id = a.name ^ ".model";
      enabled = a.enabled;
      standing = (if Option.is_none refusal then a.standing else None);
    }
  in
  {
    spec;
    window = (if Option.is_none refusal && List.exists is_on called then window else None);
    calls = List.map call called;
    refusal;
  }

(* Those that are ready, and those that are only called after all others. *)
let who_answers (steps : step list) : position list * position list =
  let all is_it =
    List.mapi (fun index (s : step) -> (index, s)) steps
    |> List.concat_map (fun (step, (s : step)) ->
           List.filter
             (fun (c : call) -> c.enabled && Option.fold ~none:false ~some:is_it c.standing)
             s.calls
           |> List.map (fun (c : call) : position ->
                  { step; account = c.account; runtime_id = c.runtime_id }))
  in
  let is_ready ({ state; cause; until } : Standing.t) =
    match state, cause, until with
    | (Verified | Unverified), _, _ | Blocked_account, Some Cause_window, None -> true
    | (Blocked | Deferred | Blocked_account), _, _ -> false
  in
  let is_last ({ state; cause; until } : Standing.t) =
    match state, cause, until with
    | Blocked, _, _
    | Deferred, _, (Some (_, Until_by_masc) | None)
    | Blocked_account, Some Cause_window, Some (_, Until_by_masc) -> true
    | (Verified | Unverified | Deferred | Blocked_account), _, _ -> false
  in
  (all is_ready, all is_last)

let answers_now steps =
  let ready, last = who_answers steps in
  List.nth_opt (ready @ last) 0

let resumes_at (steps : step list) =
  let until (c : call) =
    match c.standing with
    | Some { until = Some (at, Until_by_provider); _ } -> Some at
    | Some { until = Some (_, Until_by_masc) | None; _ } | None -> None
  in
  match List.concat_map (fun (s : step) -> List.filter_map until s.calls) steps with
  | [] -> None
  | first :: rest -> Some (List.fold_left Float.min first rest)

let order_of (s : Wire_models.t) (o : order) specs : order =
  let steps = List.map (step_of s) specs in
  let limit = if Option.is_some o.context_limit then o.context_limit else s.context_cap in
  let window =
    match List.filter_map (fun (x : step) -> x.window) steps with
    | [] -> None
    | first :: rest -> Some (List.fold_left Int.min first (Option.to_list limit @ rest))
  in
  let answers_now = answers_now steps in
  let resumes_at = if Option.is_none answers_now then resumes_at steps else None in
  { o with steps; window; answers_now; resumes_at }

let every_skip (o : order) : skip list =
  List.mapi
    (fun step (s : step) ->
      List.filter_map
        (fun (c : call) ->
          Option.map
            (fun standing : skip -> { order = o.name; step; account = c.account; standing })
            c.standing)
        s.calls)
    o.steps
  |> List.concat

let before (at : keeper_position) (o : order) =
  let rec until_it = function
    | [] -> []
    | (skip : skip) :: rest ->
        if
          String.equal at.order skip.order
          && Int.equal at.step skip.step
          && String.equal at.account skip.account
        then []
        else skip :: until_it rest
  in
  until_it (every_skip o)

let specs_of = List.map (fun (x : step) -> x.spec)

(* The steps of the spare order that read less at once than the turns of [o]. *)
let unreached (spare : order option) (o : order) =
  match spare, o.window with
  | Some spare, Some window when not (String.equal spare.name o.name) ->
      List.mapi (fun step (x : step) -> (step, x.window)) spare.steps
      |> List.filter_map (fun (step, reads) ->
             match reads with
             | Some reads when reads < window -> Some step
             | Some _ | None -> None)
  | Some _, (Some _ | None) | None, _ -> []

let settle (s : Wire_models.t) : Wire_models.t =
  let orders = List.map (fun (o : order) -> order_of s o (specs_of o.steps)) s.orders in
  let named name = List.find_opt (fun (o : order) -> String.equal o.name name) orders in
  let spare = Option.bind s.spare_order named in
  let reaches (o : order) (spare : order) =
    (not (String.equal spare.name o.name))
    && List.compare_lengths (unreached (Some spare) o) spare.steps < 0
  in
  let orders =
    List.map
      (fun (o : order) ->
        {
          o with
          spare_unreached = unreached spare o;
          goes_on_to_spare = Option.fold ~none:false ~some:(reaches o) spare;
        })
      orders
  in
  (* The memory job is measured by the length of its answers. *)
  let waits_for_a_limit (j : job) =
    Option.is_none j.max_output_tokens && String.equal j.name "librarian_memory"
  in
  let job (j : job) : job =
    let without lack =
      let lacks = if j.enabled then Some lack else None in
      { j with steps = No_steps; lacks; answers_now = None }
    in
    match j.steps, Option.bind s.default_order named with
    | Own own, _ ->
        let own = List.map (step_of s) (specs_of own) in
        { j with steps = Own own; lacks = None; answers_now = answers_now own }
    | (Followed _ | No_steps), (Some _ | None) when waits_for_a_limit j -> without Output_limit
    | (Followed _ | No_steps), Some (order : order) ->
        {
          j with
          steps = Followed order.steps;
          lacks = None;
          answers_now = order.answers_now;
        }
    | (Followed _ | No_steps), None -> without Model
  in
  let keeper (k : keeper) : keeper =
    let on = if k.follows_default then s.default_order else k.order in
    let walked =
      List.find_opt (fun (o : order) -> Option.equal String.equal (Some o.name) on) orders
    in
    let called (own : order) =
      let in_ (o : order) (at : position) : keeper_position =
        { order = o.name; step = at.step; account = at.account; runtime_id = at.runtime_id }
      in
      let ready, last = who_answers own.steps in
      let spare_ready, spare_last =
        match spare with
        | Some spare when own.goes_on_to_spare ->
            let fits (at : position) = not (List.mem at.step own.spare_unreached) in
            let ready, last = who_answers spare.steps in
            ( List.map (in_ spare) (List.filter fits ready)
            , List.map (in_ spare) (List.filter fits last) )
        | Some _ | None -> ([], [])
      in
      List.concat
        [ List.map (in_ own) ready; spare_ready; List.map (in_ own) last; spare_last ]
    in
    let next, next_after =
      match Option.fold ~none:[] ~some:called walked with
      | [] -> (None, [])
      | next :: after -> (Some next, after)
    in
    (* What it goes past, up to the call that is next. *)
    let passed (own : order) =
      let is_in_own (at : keeper_position) = String.equal at.order own.name in
      match next, spare with
      | Some at, _ when is_in_own at -> before at own
      | Some at, Some spare -> every_skip own @ before at spare
      | None, Some spare when own.goes_on_to_spare -> every_skip own @ every_skip spare
      | (Some _ | None), None | None, Some _ -> every_skip own
    in
    {
      k with
      order = Option.map (fun (o : order) -> o.name) walked;
      outside_orders = k.outside_orders && Option.is_none walked;
      next;
      next_after;
      resumes_at =
        (if Option.is_some next then None
         else Option.bind walked (fun (o : order) -> o.resumes_at));
      skipped = Option.fold ~none:[] ~some:passed walked;
    }
  in
  { s with orders; jobs = List.map job s.jobs; keepers = List.map keeper s.keepers }

let set_order (s : Wire_models.t) name specs context_limit =
  let is_it (o : order) = String.equal o.name name in
  let fresh : order =
    {
      name;
      context_limit = None;
      window = None;
      steps = [];
      answers_now = None;
      resumes_at = None;
      fusion_seats = [];
      goes_on_to_spare = false;
      spare_unreached = [];
    }
  in
  let was = Option.value ~default:fresh (List.find_opt is_it s.orders) in
  let made = order_of s { was with context_limit } specs in
  if List.exists is_it s.orders then
    { s with orders = List.map (fun (o : order) -> if is_it o then made else o) s.orders }
  else { s with orders = s.orders @ [ made ] }

let replace (s : Wire_models.t) ~service ~model (by : replacement) =
  let put kept old = match kept with Keep -> old | Clear -> None | Put value -> Some value in
  let stays = String.equal by.service service in
  let swap (x : step) : step =
    if String.equal x.spec.service service && String.equal x.spec.model model then
      let spec : spec =
        {
          service = by.service;
          model = by.model;
          effort = put by.effort x.spec.effort;
          thinking = put by.thinking x.spec.thinking;
          accounts = (if stays then x.spec.accounts else None);
          request = (if stays && not by.drops_request then x.spec.request else []);
        }
      in
      { x with spec; refusal = None }
    else x
  in
  let once steps =
    List.fold_left
      (fun kept (x : step) ->
        if List.exists (fun (y : step) -> equal_spec x.spec y.spec) kept then kept
        else x :: kept)
      [] (List.map swap steps)
    |> List.rev
  in
  let in_job (j : job) =
    match j.steps with
    | Own own -> { j with steps = Own (once own) }
    | Followed _ | No_steps -> j
  in
  {
    s with
    orders = List.map (fun (o : order) -> { o with steps = once o.steps }) s.orders;
    jobs = List.map in_job s.jobs;
  }

let set_service (s : Wire_models.t) name accounts start =
  let last = List.length accounts in
  let at (a : account) = Option.value ~default:last a.place in
  let place (a : account) = { a with place = List.find_index (String.equal a.name) accounts } in
  let put (x : service) =
    if String.equal x.name name then
      let accounts =
        List.map place x.accounts
        |> List.stable_sort (fun (a : account) (b : account) -> Int.compare (at a) (at b))
      in
      { x with start; undecided = false; accounts }
    else x
  in
  { s with services = List.map put s.services }

(* {1 Accounts that come and go} *)

let calls (s : Wire_models.t) is_called =
  let is_called_from = List.exists is_called in
  let order (o : order) = if is_called_from o.steps then Some o.name else None in
  let job (j : job) =
    match j.steps with
    | Own own when is_called_from own -> Some j.name
    | Own _ | Followed _ | No_steps -> None
  in
  let places : Wire_models_answer.places =
    { orders = List.filter_map order s.orders; jobs = List.filter_map job s.jobs; seats = [] }
  in
  places

let connect (s : Wire_models.t) ({ target; call } : connection) =
  let name, label =
    match target with
    | Of_service { service; way_in = _ } -> (service, service)
    | At_address { address = _; key = _; label } -> ("own-server", label)
  in
  let is_it (x : service) = String.equal x.name name in
  let listed =
    List.find_map
      (function
        | Wire_model_connections.Service listed when String.equal listed.name name ->
            Some listed
        | Wire_model_connections.Service _ | Wire_model_connections.Own_server _ -> None)
      Fixture.connections.connectable
  in
  let kind =
    match listed with
    | Some { way = Login | Terminal _; _ } -> Client
    | Some { way = Key | Open; _ } | None -> Api
  in
  let fresh : service =
    {
      name;
      label =
        Option.fold ~none:label
          ~some:(fun (x : Wire_model_connections.service) -> x.label)
          listed;
      kind;
      start = First;
      accounts = [];
      undecided = false;
      offers =
        Option.fold ~none:[] ~some:(fun (x : Wire_model_connections.service) -> x.offers) listed;
      unknown_model_efforts = None;
    }
  in
  let was = Option.value ~default:fresh (List.find_opt is_it s.services) in
  let count = List.length was.accounts in
  let account : account =
    {
      name = (if Int.equal count 0 then name else Printf.sprintf "%s-%d" name (count + 1));
      label = (if Int.equal count 0 then label else Printf.sprintf "%s-%d" name (count + 1));
      place = Some count;
      enabled = true;
      billing =
        Option.fold ~none:Local ~some:(fun (x : Wire_model_connections.service) -> x.billing)
          listed;
      login = None;
      login_command = None;
      same_login_as = [];
      standing = Some { state = Unverified; cause = None; until = None };
      refused_at = None;
      usage = [];
      max_concurrent = Some 4;
      lists_models = (match kind with Api -> true | Client -> false);
    }
  in
  let made = { was with accounts = was.accounts @ [ account ] } in
  let services =
    if List.exists is_it s.services then
      List.map (fun x -> if is_it x then made else x) s.services
    else s.services @ [ made ]
  in
  let s = { s with services } in
  let goes_on (o : order) =
    match call with
    | Some ({ order; model; effort } : first_call) when String.equal o.name order ->
        let spec : spec =
          { service = name; model; effort; thinking = None; accounts = None; request = [] }
        in
        { o with steps = o.steps @ [ step_of s spec ] }
    | Some _ | None -> o
  in
  (settle { s with orders = List.map goes_on s.orders }, name, account.name)

(* What calls an account of the service, once everything is saved. *)
let connected_as (s : Wire_models.t) ~service account : Wire_models_answer.connected =
  let is_called (x : step) =
    String.equal x.spec.service service && Option.is_none x.spec.accounts
  in
  { account; places = calls s is_called }

let disconnect (s : Wire_models.t) name =
  let is_it (a : account) = String.equal a.name name in
  let leave (x : service) =
    { x with accounts = List.filter (fun a -> not (is_it a)) x.accounts }
  in
  let stays (x : step) =
    match x.calls with
    | [ call ] -> not (String.equal call.account name)
    | [] | _ :: _ :: _ -> true
  in
  let order (o : order) = { o with steps = List.filter stays o.steps } in
  let job (j : job) =
    match j.steps with
    | Own own -> (
        match List.filter stays own with
        | [] -> { j with steps = No_steps }
        | _ :: _ as own -> { j with steps = Own own })
    | Followed _ | No_steps -> j
  in
  {
    s with
    orders = List.map order s.orders;
    jobs = List.map job s.jobs;
    services = List.map leave s.services;
  }

let apply (s : Wire_models.t) = function
  | Set_order { order; steps; max_context } -> set_order s order steps max_context
  | Remove_order { order } ->
      let orders =
        List.filter (fun (o : order) -> not (String.equal o.name order)) s.orders
      in
      { s with orders }
  | Assign { keepers; order } ->
      let put (k : keeper) =
        if List.exists (String.equal k.name) keepers then
          { k with follows_default = Option.is_none order; order }
        else k
      in
      { s with keepers = List.map put s.keepers }
  | Replace_model { service; model; with_ } -> replace s ~service ~model with_
  | Set_service { service; accounts; start } -> set_service s service accounts start
  | Setting (Set_default { order }) -> { s with default_order = Some order }
  | Setting (Set_spare { order }) -> { s with spare_order = order }
  | Setting
      (Describe_model
         { service; model; max_context; tools_support; efforts; images_support }) ->
      let is_it (o : offer) = String.equal o.model model in
      let or_as_it_was said was = match said with Some _ -> said | None -> was in
      let put (x : service) =
        let was = List.find_opt is_it x.offers in
        let offer : offer =
          {
            model;
            window = Some max_context;
            efforts = or_as_it_was efforts (Option.bind was (fun (o : offer) -> o.efforts));
            thinking_switch = false;
            takes_tools = tools_support <> Some false;
            takes_images =
              or_as_it_was images_support
                (Option.bind was (fun (o : offer) -> o.takes_images));
            makes_images = None;
            described = true;
          }
        in
        if not (String.equal x.name service) then x
        else if Option.is_none was then { x with offers = x.offers @ [ offer ] }
        else { x with offers = List.map (fun o -> if is_it o then offer else o) x.offers }
      in
      { s with services = List.map put s.services }
  | Set_job_steps { job; steps } ->
      let steps =
        match steps with
        | None -> No_steps
        | Some specs -> Own (List.map (step_of s) specs)
      in
      let put (j : job) = if String.equal j.name job then { j with steps } else j in
      { s with jobs = List.map put s.jobs }
  | Setting (Limit_job { job; max_output_tokens = count }) ->
      let put (j : job) =
        if String.equal j.name job then { j with max_output_tokens = count } else j
      in
      { s with jobs = List.map put s.jobs }
  | Setting (Disconnect_account { account; with_steps = _ }) -> disconnect s account
  | Set_media { seat; step } ->
      let put (m : media) =
        if m.seat = seat then { m with step = Option.map (step_of s) step } else m
      in
      { s with media = List.map put s.media }
  | Setting
      ( Rename_order _ | Set_context_cap _ | Forget_model _ | Enable_account _
      | Label_account _ | Limit_account _ | Enable_job _ ) ->
      failwith "no scene saves this"

(* {1 A server} *)

type answers =
  | Saves
  | Keeps_waiting  (** What is saved has no answer yet. *)
  | Breaks_off  (** What came of a save is not known. *)
  | Breaks_off_next  (** One save is answered. What comes of the next is not known. *)
  | Finds_a_bad_file
      (** One save is answered. Then the file changes outside, and cannot be used. *)
  | Is_overtaken  (** Somebody else saves once a save was read. *)
  | Silent  (** The settings are still on their way. *)
  | Broken
  | Refuses of Wire_models_answer.refusal list
  | Refuses_once of Wire_models_answer.refusal list

type looks =
  | Finds of Wire_model_connections.t
  | Looking  (** It has not found out yet. *)
  | Cannot_look

(* What the server gets to know from others. *)
type others = {
  looks : looks;
  asked : spec -> Wire_model_check.outcome option;
      (** [None] while no answer comes. *)
  is_cut_off : bool;  (** No more answers come before all of them are there. *)
  greets : Wire_model_login.told list;  (** The client, once its login began. *)
  takes : Wire_model_login.told list;  (** The client, once something was typed. *)
  lists : (Wire_model_listing.answer, Msg.http_error) result;
}

type server = {
  mutable answers : answers;
  mutable others : others;
  mutable settings : Wire_models.t;
  mutable before : Wire_models.t;
  mutable elsewhere : (Wire_models.t -> Wire_models.t) option;
      (** What somebody else saves right after this screen read the settings. *)
  mutable reads : int;
  mutable saves : int;
}

let now = Clock.Mono.of_ns 10_000_000_000L
let undo = undo_of_answer [ `Assoc [ ("change", `String "back") ] ]

let read server =
  let settings = server.settings in
  Option.iter
    (fun edit -> server.settings <- { (settle (edit settings)) with revision = "r9" })
    server.elsewhere;
  server.elsewhere <- None;
  if server.answers = Is_overtaken && server.saves > 0 then (
    server.answers <- Saves;
    server.settings <- { settings with revision = "r9" });
  settings

let save server changes =
  server.saves <- server.saves + 1;
  let was = server.settings in
  let revision = Printf.sprintf "r%d" (server.saves + 1) in
  let next, connected =
    match changes with
    | Edit changes -> (settle (List.fold_left apply was changes), None)
    | Undo _ -> (server.before, None)
    | Connect { account; along } ->
        let next, service, account = connect was account in
        let next = settle (List.fold_left apply next along) in
        (next, Some (connected_as next ~service account))
  in
  let has_gone =
    match changes with
    | Edit changes ->
        List.exists
          (function
            | Setting (Disconnect_account _) -> true
            | Set_order _ | Remove_order _ | Assign _ | Replace_model _ | Set_service _
            | Set_job_steps _ | Set_media _ | Setting _ -> false)
          changes
    | Undo _ | Connect _ -> false
  in
  server.settings <- { next with revision; file = Running };
  server.before <- was;
  let undo = if has_gone then None else Some undo in
  Wire_models_answer.Saved { revision; undo; warnings = []; connected }

let let_go server login =
  let stays (x : Wire_model_connections.found) =
    match x.source with
    | Kept_login kept -> not (String.equal kept login)
    | Own_login _ | Environment _ | Local_server -> true
  in
  match server.others.looks with
  | Finds connections ->
      let found = List.filter stays connections.found in
      server.others <- { server.others with looks = Finds { connections with found } }
  | Looking | Cannot_look -> ()

(* An account that answered is written down as one that answers. *)
let note_answers server outcomes =
  let has_answered name =
    List.exists
      (function
        | Some (Wire_model_check.Answered { account; _ }) -> String.equal account name
        | Some
            ( Wire_model_check.Silent _ | Wire_model_check.Cannot_be_asked _
            | Wire_model_check.Unread _ )
        | None ->
            false)
      outcomes
  in
  let note (a : account) =
    if has_answered a.name then
      { a with standing = Some { state = Verified; cause = None; until = None } }
    else a
  in
  let services =
    List.map
      (fun (x : service) -> { x with accounts = List.map note x.accounts })
      server.settings.services
  in
  server.settings <- settle { server.settings with services }

let error = Msg.Http_error { status = 500; body = ""; api_error = None }

let changed =
  let notice =
    Wire_observer.Observation_changed { topic = `Runtime_resolved; scope = `Workspace }
  in
  Msg.Sse_observer_delivery { cursor = Some 1; decoded = Wire_observer.Event notice }

let rec run server m cmds =
  List.fold_left
    (fun (m : Model.t) cmd ->
      let reply reply = step server (Msg.Http_reply { epoch = m.epoch; reply }) m in
      let tell attempt (m : Model.t) news =
        step server (Msg.Models_told { epoch = m.epoch; attempt; news }) m
      in
      match cmd with
      | Cmd.Http_get { req = Cmd.Get_model_settings; _ } -> (
          server.reads <- server.reads + 1;
          match server.answers with
          | Silent -> m
          | Broken -> reply (Msg.Reply_model_settings (Error error))
          | Saves | Keeps_waiting | Breaks_off | Breaks_off_next | Finds_a_bad_file
          | Is_overtaken | Refuses _
          | Refuses_once _ ->
              reply (Msg.Reply_model_settings (Ok (read server))))
      | Cmd.Http_post { req = Cmd.Post_models { expected_revision; changes }; _ } ->
          (* The file is the one the server compares with. *)
          let on_disk =
            Option.value (Wire_models.unread server.settings)
              ~default:server.settings.revision
          in
          let answer =
            match server.answers with
            | Keeps_waiting -> None
            | Breaks_off -> Some (Error error)
            | Breaks_off_next ->
                server.answers <- Breaks_off;
                Some (Ok (save server changes))
            | Finds_a_bad_file ->
                let answer = save server changes in
                let message = "runtime.toml line 41: this line is not finished" in
                server.answers <- Refuses [ Invalid { message } ];
                server.settings <-
                  {
                    server.settings with
                    file = Unread { revision = "r5"; is_running = true };
                  };
                Some (Ok answer)
            | Refuses refusals -> Some (Ok (Wire_models_answer.Refused refusals))
            | Refuses_once refusals ->
                server.answers <- Saves;
                Some (Ok (Wire_models_answer.Refused refusals))
            | Saves | Is_overtaken | Silent | Broken ->
                Some
                  (Ok
                     (if String.equal expected_revision on_disk then save server changes
                      else Wire_models_answer.Revision_conflict))
          in
          Option.fold ~none:m ~some:(fun answer -> reply (Msg.Reply_models answer)) answer
      | Cmd.Http_get { req = Cmd.Get_model_connections; _ } -> (
          match server.others.looks with
          | Finds connections -> reply (Msg.Reply_model_connections (Ok connections))
          | Cannot_look -> reply (Msg.Reply_model_connections (Error error))
          | Looking -> m)
      | Cmd.Http_post { req = Cmd.Post_model_listing { account }; _ } ->
          reply (Msg.Reply_model_listing { account; result = server.others.lists })
      | Cmd.Http_post { req = Cmd.Post_model_account_key { attempt; _ }; _ } ->
          reply (Msg.Reply_model_account_key { attempt; result = Ok () })
      | Cmd.Http_post { req = Cmd.Post_model_login_removal { attempt; login; service }; _ } ->
          let_go server login;
          reply (Msg.Reply_model_login_removal { attempt; service; result = Ok () })
      | Cmd.Http_post { req = Cmd.Post_model_login { attempt; login = _; request }; _ } -> (
          let m = reply (Msg.Reply_model_login { attempt; request; result = Ok () }) in
          match request, server.others.takes with
          | Write _, (_ :: _ as told) ->
              let m = List.fold_left (fun m x -> tell attempt m (Msg.Login_told x)) m told in
              tell attempt m (Msg.Login_ended (Ok ()))
          | Write _, [] | Stop, _ -> m)
      | Cmd.Http_get { req = Cmd.Get_model_login { attempt; login }; _ } ->
          reply (Msg.Reply_model_login_state { attempt; login; result = Error error })
      | Cmd.Http_post_stream { req = Cmd.Stream_model_login { attempt; start = _ }; _ } ->
          List.fold_left
            (fun m x -> tell attempt m (Msg.Login_told x))
            m server.others.greets
      | Cmd.Http_post_stream { req = Cmd.Stream_model_check { attempt; steps }; _ } ->
          let outcomes = List.map server.others.asked steps in
          note_answers server outcomes;
          let hear (m, step) outcome =
            let news = Option.map (fun outcome -> Msg.Check_told { step; outcome }) outcome in
            (Option.fold ~none:m ~some:(tell attempt m) news, step + 1)
          in
          let m, _ = List.fold_left hear (m, 0) outcomes in
          let m =
            if List.for_all Option.is_some outcomes then
              tell attempt m (Msg.Check_ended (Ok ()))
            else if server.others.is_cut_off then
              tell attempt m (Msg.Check_ended (Error error))
            else m
          in
          step server (Msg.Sse_event { epoch = m.epoch; event = changed }) m
      | _ -> m)
    m (Cmd.flatten cmds)

and step server msg m =
  let m, cmds = Update.step ~now m msg in
  run server m cmds

(* {1 Keys and frames} *)

let keys_of word : Keymap.Input.key_event list =
  let press key : Keymap.Input.key_event =
    { key; mods = { ctrl = false; alt = false; shift = false } }
  in
  match word with
  | "enter" -> [ press Enter ]
  | "esc" -> [ press Escape ]
  | "tab" -> [ press Tab ]
  | "up" -> [ press Up ]
  | "down" -> [ press Down ]
  | "left" -> [ press Left ]
  | "right" -> [ press Right ]
  | "end" -> [ press End ]
  | "space" -> [ press (Char " ") ]
  | "ctrl-d" ->
      [ { key = Char "d"; mods = { ctrl = true; alt = false; shift = false } } ]
  | letters ->
      String.to_seq letters
      |> Seq.map (fun c -> press (Char (String.make 1 c)))
      |> List.of_seq

let row_text grid y =
  let row = Buffer.create 256 in
  for x = 0 to Cell_grid.cols grid - 1 do
    match (Cell_grid.get grid ~x ~y).glyph with
    | Empty -> Buffer.add_char row ' '
    | Ascii c -> Buffer.add_char row c
    | Braille mask -> Buffer.add_string row (Cell_grid.braille_utf8 mask)
    | Utf8 text -> Buffer.add_string row text
    | Continuation -> ()
  done;
  Buffer.contents row

let draw (model : Model.t) =
  let { cols; rows } : Model.viewport = model.viewport in
  let grid = Cell_grid.create ~cols ~rows in
  let cache = Card.Cache.create () in
  let (_ : Presenter.cursor) =
    Chrome.render_frame ~model ~cache
      ~render_body:(fun rect grid -> Screen_runtime.render ~model ~cache ~rect grid)
      ~render_overlay:(fun _ _ -> ())
      grid
  in
  print_endline (String.make cols '-');
  for y = 0 to rows - 1 do
    print_endline (row_text grid y)
  done

type scene = {
  name : string;
  from : Wire_models.t;
  answers : answers;
  elsewhere : (Wire_models.t -> Wire_models.t) option;
  others : others;
  keys : string;  (** Words apart. [!] draws what is there. *)
}

let play { name; from; answers; elsewhere; others; keys } lang (cols, rows) =
  Printf.printf "\n=== %s | %dx%d %s | %s\n" name cols rows (Say.lang_code lang) keys;
  let server =
    { answers; others; settings = from; before = from; elsewhere; reads = 0; saves = 0 }
  in
  let m = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows () in
  let start =
    {
      m with
      lang;
      tz_offset_sec = 32_400;
      terminal_focused = true;
      freshness = { m.freshness with last_wall_unix = Fixture.now };
    }
  in
  let word (m, pressed) = function
    | "!" ->
        draw m;
        (m, pressed)
    | word ->
        let keys = keys_of word in
        ( List.fold_left (fun m key -> step server (Msg.Key_event key) m) m keys,
          pressed + List.length keys )
  in
  let m, pressed = List.fold_left word (start, 0) (String.split_on_char ' ' keys) in
  draw m;
  Printf.printf "keys %d, reads %d, saves %d\n" pressed server.reads server.saves

(* {1 The scenes} *)

(* The first model of the default order asks for an effort it does not take. *)
let misfit =
  let refusal = Some "\"gpt-6.2-sol\" takes one of low, high at codex" in
  let mark (o : order) =
    match o.steps with
    | first :: rest when String.equal o.name "main" ->
        { o with steps = { first with refusal } :: rest }
    | _ :: _ | [] -> o
  in
  settle { Fixture.settings with orders = List.map mark Fixture.settings.orders }

(* Somebody else puts another model first in the default order. *)
let put_first_elsewhere (s : Wire_models.t) =
  replace s ~service:"codex" ~model:"gpt-6.2-sol"
    {
      service = "codex";
      model = "gpt-6.3-astra";
      effort = Keep;
      thinking = Keep;
      drops_request = false;
    }

let without_first_step name (s : Wire_models.t) =
  let take_out (o : order) =
    if String.equal o.name name then { o with steps = List.drop 1 o.steps } else o
  in
  { s with orders = List.map take_out s.orders }

(* The default is something else than an order. *)
let on_no_order orders =
  let elsewhere (k : keeper) = { k with outside_orders = true } in
  settle
    {
      Fixture.settings with
      orders;
      default_order = None;
      keepers = List.map elsewhere Fixture.settings.keepers;
    }

(* The server runs nothing, and shows what the file gives everybody. *)
let nothing_runs_in (settings : Wire_models.t) file =
  let idle_order (o : order) =
    { o with answers_now = None; resumes_at = None; goes_on_to_spare = false }
  in
  let idle_job (j : job) = { j with answers_now = None; resumes_at = None } in
  let idle (k : keeper) =
    { k with next = None; next_after = []; resumes_at = None; skipped = [] }
  in
  let unjudged (a : account) = { a with standing = None } in
  let services =
    List.map
      (fun (x : service) -> { x with accounts = List.map unjudged x.accounts })
      settings.services
  in
  let s = settle { settings with services } in
  {
    s with
    file;
    orders = List.map idle_order s.orders;
    jobs = List.map idle_job s.jobs;
    keepers = List.map idle s.keepers;
  }

let nothing_runs = nothing_runs_in Fixture.settings

(* An account with a limit for one model beside those for all, last heard of
   yesterday. *)
let several_limits =
  let heard (a : account) =
    if String.equal a.name "claude-home" then
      let yesterday (u : usage) = { u with observed_at = Fixture.now -. 90_000.0 } in
      let of_one (u : usage) = { u with label = Some "Opus"; used_fraction = Some 0.97 } in
      let usage = List.map yesterday a.usage in
      { a with usage = usage @ List.map of_one (List.take 1 usage) }
    else a
  in
  let services =
    List.map
      (fun (x : service) -> { x with accounts = List.map heard x.accounts })
      Fixture.settings.services
  in
  { Fixture.settings with services }

let signed_in =
  let login = function
    | "claude-home" | "codex-home" -> Some "sample@example.test"
    | "claude-team-a" | "codex-team-a" -> Some "sample.person@team-a.example.test"
    | "claude-team-b" -> Some "b@example.test"
    | "codex-team-b" -> Some "팀 B"
    | "glm-home" -> Some "sample@example.test"
    | _ -> None
  in
  let services =
    List.map
      (fun (x : service) ->
        let signed (a : account) = { a with login = login a.name } in
        { x with accounts = List.map signed x.accounts })
      Fixture.settings.services
  in
  { Fixture.settings with services }

(* No order calls Codex, so its next account is asked where to go. *)
let nobody_calls_codex =
  let is_other (s : step) = not (String.equal s.spec.service "codex") in
  let without (o : order) = { o with steps = List.filter is_other o.steps } in
  { Fixture.settings with orders = List.map without Fixture.settings.orders }

(* OpenRouter has a second account, and is called on the first one too or not. *)
let with_a_team ~home =
  let another (x : service) =
    match x.accounts with
    | first :: _ when String.equal x.name "openrouter" ->
        let team =
          { first with name = "openrouter-team"; label = "팀 A"; place = Some 1; usage = [] }
        in
        { x with accounts = [ { first with place = home }; team ] }
    | _ :: _ | [] -> x
  in
  { Fixture.settings with services = List.map another Fixture.settings.services }

(* An official client that goes by a key its environment gives it. *)
let goes_by_a_key =
  let by_key (a : account) =
    if String.equal a.name "muse-team-a" then { a with billing = Api_key } else a
  in
  let services =
    List.map
      (fun (x : service) -> { x with accounts = List.map by_key x.accounts })
      Fixture.settings.services
  in
  { Fixture.settings with services }

let with_standing (standing : Standing.t) is_it (s : Wire_models.t) =
  let put (a : account) = if is_it a.name then { a with standing = Some standing } else a in
  let services =
    List.map (fun (x : service) -> { x with accounts = List.map put x.accounts }) s.services
  in
  settle { s with services }

let claude_comes_last =
  with_standing
    { state = Deferred; cause = Some Cause_window;
      until = Some (Fixture.now +. 1800.0, Standing.Until_by_masc) }
    (String.starts_with ~prefix:"claude")

(* MASC lets both accounts of an order rest for a while, and calls one all the
   same as nobody else is left. *)
let resting_a_while =
  let until = Some (Fixture.now +. 45.0, Standing.Until_by_masc) in
  with_standing
    { state = Deferred; cause = Some Cause_rate; until }
    (fun name -> List.mem name [ "claude-talk"; "openrouter-home" ])
    Fixture.settings

(* Its allowance ran out and nobody said when it is back. It is called in its
   turn all the same, before others that are ready. *)
let tried_in_its_turn =
  with_standing
    { state = Blocked_account; cause = Some Cause_window; until = None }
    (String.equal "claude-home") Fixture.settings

(* Nobody of the default order can be called before 13:40. *)
let default_order_rests =
  let until = Some (Fixture.now +. 1_800.0, Standing.Until_by_provider) in
  with_standing
    { state = Deferred; cause = Some Cause_window; until }
    (fun name ->
      List.exists
        (fun service -> String.starts_with ~prefix:service name)
        [ "codex-"; "claude-"; "glm-" ])

(* The spare order goes on to a model that takes longer turns than its first. *)
let wider_spare =
  let steps_of name =
    List.concat_map
      (fun (o : order) -> if String.equal o.name name then o.steps else [])
      Fixture.settings.orders
  in
  let widen (o : order) =
    if String.equal o.name "spare" then
      { o with steps = o.steps @ List.tl (steps_of "quick-answers") }
    else o
  in
  { Fixture.settings with orders = List.map widen Fixture.settings.orders }

(* All its accounts are off, so nobody counts the steps that call it. *)
let codex_is_off =
  let off (a : account) = { a with enabled = false } in
  let turn_off (x : service) =
    if String.equal x.name "codex" then { x with accounts = List.map off x.accounts } else x
  in
  settle { Fixture.settings with services = List.map turn_off Fixture.settings.services }

let the_spare_order_rests =
  with_standing
    {
      state = Deferred;
      cause = Some Cause_window;
      until = Some (Fixture.now +. 1_800.0, Standing.Until_by_provider);
    }
    (String.starts_with ~prefix:"workshop")
    Fixture.settings

let with_job edit =
  { Fixture.settings with jobs = List.map edit Fixture.settings.jobs }

(* The settings name no model for the first two jobs, and there is no default
   order to follow either, for them or for a Keeper. *)
let jobs_without_a_model =
  let unset (j : job) =
    match j.name with
    | "librarian_exact" -> { j with steps = No_steps }
    | "librarian_memory" -> { j with steps = No_steps; max_output_tokens = None }
    | _ -> j
  in
  settle { (with_job unset) with default_order = None }

let job_without_a_length =
  settle
    (with_job (fun (j : job) ->
         if String.equal j.name "librarian_memory" then
           { j with steps = No_steps; max_output_tokens = None }
         else j))

(* The default order answers. Nobody in it can do one of the jobs that follow it,
   nobody can do the other before 14:20, and a third has a model that cannot. *)
let jobs_nobody_does =
  with_job (fun (j : job) ->
      let idle = { j with answers_now = None } in
      match j.name with
      | "workspace_memory_curator" | "board_attention_exact" ->
          { idle with lacks = Some Able_account }
      | "hitl_auto_judge" -> { idle with resumes_at = Some (Fixture.now +. 4_200.0) }
      | _ -> j)

(* The first account is connected and nothing is set yet. *)
let just_connected =
  let is_connected (x : service) = String.equal x.name "claude-code" in
  let fresh (k : keeper) = { k with follows_default = true; last_answered = None } in
  let unset (j : job) = { j with steps = No_steps; max_output_tokens = None } in
  settle
    {
      Fixture.blank with
      services = List.filter is_connected Fixture.settings.services;
      keepers = List.map fresh (List.take 2 Fixture.settings.keepers);
      jobs = List.map unset Fixture.settings.jobs;
    }

(* An account the internal jobs cannot call until a person writes a number. *)
let count_missing : Wire_models_answer.refusal = Count_missing { account = "codex-home" }

(* The first model of the default order cannot do a job that followed it. *)
let cannot_do_it : Wire_models_answer.refusal =
  Cannot_judge
    {
      place = { owner = Some (In_job "workspace_memory_curator"); step = Some 0 };
      service = "codex";
      model = "gpt-6.2-sol";
    }

(* Turning off the only account of the spare order leaves it with nobody. *)
let nobody_left : Wire_models_answer.refusal =
  Nobody_answers { place = { owner = Some (In_order "spare"); step = None } }

let effort_refused : Wire_models_answer.refusal =
  Effort_not_taken
    {
      place = { owner = Some (In_order "main"); step = Some 0 };
      takes = [ Effort_low; Effort_high ];
    }

(* {2 Connecting} *)

let account_of (spec : spec) =
  match spec.accounts with
  | Some (name :: _) -> name
  | Some [] | None -> (
      let is_it (x : service) = String.equal x.name spec.service in
      match List.find_opt is_it Fixture.settings.services with
      | Some { accounts = account :: _; _ } -> account.name
      | Some { accounts = []; _ } | None -> spec.service)

let answered (spec : spec) : Wire_model_check.outcome option =
  Some (Answered { account = account_of spec; model = Some spec.model; seconds = 1.8 })

let silent why (spec : spec) : Wire_model_check.outcome option =
  Some
    (Silent
       { account = account_of spec; why; message = "the server's own words"; detail = None })

let page =
  "https://login.example.test/oauth/authorize?code=true&client_id=made-up-for-this-\
   print&response_type=code&scope=user%3Ainference&state=a1b2c3d4e5f6"

let on_the_server =
  let says ?window ?takes_tools ?takes_images ?efforts model : Wire_model_listing.model =
    { model; window; takes_tools; takes_images; efforts; thinking_switch = false }
  in
  [
    says "x-ai/grok-4.7" ~window:500_000 ~takes_tools:true ~takes_images:true;
    says "x-ai/grok-9" ~window:2_000_000 ~takes_tools:true
      ~efforts:[ Effort_low; Effort_high ];
    says "x-ai/grok-9-mini";
    says "x-ai/grok-9-draws" ~window:64_000 ~takes_tools:false;
  ]

(* The server has a key that Claude Code takes before its login. *)
let claude_code_on_a_key =
  let on_a_key (x : Wire_model_connections.found) =
    match x.source with
    | Own_login _ ->
        let source = Wire_model_connections.Own_login { variable = Some "ANTHROPIC_API_KEY" } in
        { x with source; login = None; same_login_as = [] }
    | Kept_login _ | Environment _ | Local_server -> x
  in
  let connections = Fixture.connections in
  { connections with found = List.map on_a_key connections.found }

let others =
  {
    looks = Finds Fixture.connections;
    asked = answered;
    is_cut_off = false;
    greets =
      [
        Begun { login = "login-1" };
        Page { address = Some page; code = None };
        Wrote { is_screen = false; text = "Paste code here if prompted > " };
      ];
    takes = [ Signed_in { login = "login-1" } ];
    lists = Ok (Models on_the_server);
  }

(* The client shows a whole screen and a code to type on its page. *)
let on_a_page =
  {
    others with
    greets =
      [
        Begun { login = "login-1" };
        Page
          { address = Some "https://login.example.test/device"; code = Some "WXYZ-12345" };
        Wrote
          {
            is_screen = true;
            text =
              "Follow these steps to sign in\n\n1. Open this link in your browser\n   \
               https://login.example.test/device\n\n2. Enter this one-time code\n   \
               WXYZ-12345\n\nDevice codes are a common phishing target. Never share this \
               code.\n";
          };
      ];
  }

let not_signed_in =
  { others with takes = [ Not_signed_in "OAuth error: Invalid code. Please make sure the \
                                         full code was copied" ] }

(* The client says something, and then the connection is gone. *)
let nobody_heard_the_end =
  { others with takes = [ Wrote { is_screen = false; text = "Checking the code\n" } ] }

(* Each step of an order is answered in another way. *)
let one_of_each =
  let asked (spec : spec) =
    match spec.service with
    | "codex" -> silent Used_up spec
    | "claude-code" -> answered spec
    | _ -> silent Timed_out spec
  in
  { others with asked }

let still_asking =
  let asked (spec : spec) =
    if String.equal spec.service "claude-code" then answered spec else None
  in
  { others with asked }

let cut_off = { still_asking with is_cut_off = true }

let nobody owner step : Wire_models_answer.refusal =
  Nobody_answers { place = { owner = Some owner; step } }

(* The steps that call the only GLM account. *)
let calls_of_glm =
  [
    nobody (In_order "main") (Some 2);
    nobody (In_order "reviewers") (Some 2);
    nobody (In_order "old-main") (Some 1);
    nobody (In_job "librarian_exact") (Some 1);
    nobody (In_job "librarian_memory") (Some 0);
    nobody (In_job "board_attention_exact") (Some 0);
  ]

(* The spare order has no other step than that of the workshop. *)
let calls_of_the_workshop =
  [
    nobody (In_order "spare") (Some 0);
    nobody (In_order "spare") None;
    nobody (In_job "librarian_memory") (Some 1);
  ]

let down count = String.concat " " (List.init count (fun _ -> "down"))

let scene ?(from = Fixture.settings) ?(answers = Saves) ?elsewhere ?(others = others) name keys
    =
  { name; from; answers; elsewhere; others; keys }

let first = scene "the screen" "5"

let scenes =
  [
    scene "1 a new order of three models" "5 n enter ! + sol ! + 5.4 ! enter";
    scene "2 one more model" "5 + sonnet ! enter";
    scene "3 another model in a step" "5 down enter opus down ! enter";
    scene "4 a Keeper on another order" "5 w plan ! enter down ! enter";
    scene "5 accounts in another order" "5 tab ! down >";
    scene "three models for everybody" "5 n enter + sol + 5.4 enter up up up enter ! enter";
    scene "one model replaced everywhere" "5 down e opus down ! enter";
    scene "undone" "5 + sonnet enter u ! u";
    scene "undone after somebody else saved" "5 + sonnet enter u ! u ! s"
      ~answers:Is_overtaken;
    scene "everybody moved back" "5 n enter + sol + 5.4 enter up up up enter enter ! u ! u";
    scene "one Keeper on an order of its own" "5 n enter sonnet ! enter ! w plan enter sonnet ! enter";
    scene "whose accounts they are" "5 tab ! down down" ~from:signed_in;
    scene "a model that makes the order read less" "5 + inkling ! enter";
    scene "a model that makes several orders read less" "5 down e inkling ! enter";
    scene "settings of an order and of an account" "5 enter ! esc tab down enter";
    scene "the jobs" "5 tab tab ! enter";
    scene "a Keeper goes where it reads less" "5 w plan enter reviewers ! enter";
    scene "everybody goes where they read less" ("5 " ^ down 4 ^ " enter ! enter");
    scene "kept aside" "5 tab down enter ! enter ! enter ! enter";
    scene "turned off" "5 tab down enter down down down";
    scene "an order Fusion uses" "5 down down down down ! d ! e opus";
    scene "the default limit" "5 up ! enter";
    scene "no such service" "5 + no-such-service space gpt-9";
    scene "the last Keeper leaves an order" "5 w novel ! enter main ! enter";
    scene "a model found on one account of two" "5 + grok-9 enter ! enter"
      ~from:(with_a_team ~home:(Some 0));
    scene "a model found where nobody calls" "5 + grok-9 enter ! enter"
      ~from:(with_a_team ~home:None);
    scene "a model found where a step does not call" ("5 " ^ down 10 ^ " e grok-9 enter !")
      ~from:(with_a_team ~home:None);
    scene "a model nobody knows"
      ("5 + glm-6 " ^ down 5 ^ " ! enter ! 262k right ! enter");
    scene "a size saved before anybody read what it does"
      ("5 + glm-6 " ^ down 5 ^ " enter 100 right ! enter");
    scene "an effort nobody knows of" "5 + inkling right right right right right ! enter";
    scene "what is written down of a model" ("5 tab " ^ down 16 ^ " ! enter ! right ! enter");
    scene "a model that reads images" "5 end up ! enter inkling ! enter";
    scene "a step whose settings do not fit" "5 down ! w plan" ~from:misfit;
    scene "jobs without a model" "5 tab tab ! enter sonnet enter" ~from:jobs_without_a_model;
    scene "a job that follows the default order"
      "5 tab tab down down down down down down down ! enter ! up enter ! down enter";
    scene "one model for a job that follows the default order"
      "5 tab tab down down down down down down down + haiku ! enter";
    scene "a job that waits for its answer length"
      "5 tab tab down down down ! enter ! 8k enter" ~from:job_without_a_length;
    scene "jobs nobody does" "5 ! tab tab down down down down down down down"
      ~from:jobs_nobody_does;
    scene "a job that calls an account without a number"
      "5 tab tab down down down down down down down enter" ~answers:(Refuses [ count_missing ]);
    scene "a job that goes without one of the models"
      "5 tab tab down down down down down down down enter"
      ~answers:(Refuses_once [ cannot_do_it ]);
    scene "another default order" "5 down down down down enter down ! enter";
    scene "the default order removed" "5 d ! enter";
    scene "a refused change" "5 down enter opus down enter"
      ~answers:(Refuses [ effort_refused ]);
    scene "a change that would leave an order empty" "5 down enter opus down enter"
      ~answers:(Refuses [ nobody_left; effort_refused ]);
    scene "changed by somebody else too" "5 down enter opus down enter"
      ~elsewhere:put_first_elsewhere;
    scene "the file changed on disk" "5"
      ~from:{ Fixture.settings with file = Unread { revision = "r5"; is_running = true } };
    scene "the server refuses the file" "5 ! w planner"
      ~from:
        (nothing_runs
           (Rejected
              "runtime.toml: keepers.runtime.assignments.planner: nothing is called \"mian\""));
    scene "the server waits for the file" "5 ! w planner ! esc r"
      ~from:(nothing_runs (Unread { revision = "r5"; is_running = false }));
    scene "several limits" "5 tab ! down" ~from:several_limits;
    scene "replaced where accounts are chosen" ("5 " ^ down 9 ^ " e sol ! enter");
    scene "steps made one" "5 down down e sol right right right ! enter";
    scene "nobody knows whether it was saved" "5 + sonnet enter ! esc" ~answers:Breaks_off;
    scene "an effort for a model others call" "5 + inkling right right right";
    scene "two accounts in no order" "5 tab tab up up ! up up" ~from:Fixture.undecided;
    scene "Keepers on something else" "5 ! w planner ! esc tab up up ! enter ! enter"
      ~from:(on_no_order Fixture.settings.orders);
    scene "no order yet" "5 ! n enter ! enter" ~from:(on_no_order []);
    scene "old settings the server refuses" "5"
      ~from:
        (nothing_runs_in (on_no_order [])
           (Rejected "runtime.toml: runtime.lanes.fast: nothing is called \"glm-6\""));
    scene "an account where no order is" "5 a deepseek ! enter ! enter ! enter"
      ~from:(on_no_order []);
    scene "the model somebody else took out" "5 down t esc ! d"
      ~elsewhere:(without_first_step "main");
    scene "just connected" "5 ! n enter ! tab tab" ~from:just_connected;
    scene "called again though it rests" "5 w discord" ~from:resting_a_while;
    scene "the spare order goes on too" "5 w discord";
    scene "the spare order cannot answer either" "5 w discord" ~from:the_spare_order_rests;
    scene "an order reads less with a new account" "5 a codex enter ! esc" ~from:codex_is_off;
    scene "tried again in its turn" "5 w plan" ~from:tried_in_its_turn;
    scene "the spare order takes over" "5 w plan ! esc tab up up up up"
      ~from:(default_order_rests wider_spare);
    scene "a model outside the orders answers" "5 ! w planner"
      ~from:
        (let s = default_order_rests Fixture.settings in
         let outside (k : keeper) =
           if Option.is_none k.next then { k with outside_orders = true } else k
         in
         { s with keepers = List.map outside s.keepers });
    scene "a turn that leaves the orders" "5 ! w discord"
      ~from:
        (let goes_on (k : keeper) =
           if k.order = Some "quick-answers" then { k with outside_orders = true } else k
         in
         { resting_a_while with keepers = List.map goes_on resting_a_while.keepers });
    scene "an undo and a file that is refused" "5 + sonnet enter ! u ! s ! r ! esc"
      ~answers:Finds_a_bad_file;
    scene "nobody knows whether it was undone" "5 + sonnet enter u" ~answers:Breaks_off_next;
    scene "the spare order reads less" "5 w plan ! esc tab up up up"
      ~from:(default_order_rests Fixture.settings);
    scene "C1 a login of this computer" "5 a ! enter ! esc";
    scene "C1 a client that spends a key" "5 a ! anthropic ! enter !"
      ~others:{ others with looks = Finds claude_code_on_a_key };
    scene "C2 another subscription" "5 a claude down ! enter ! code ! enter ! esc";
    scene "C3 a key for a service that is called" "5 a glm ! enter ! key ! enter ! esc";
    scene "C4 a key for a service no order calls"
      "5 a deepseek down ! enter ! down enter ! key enter ! esc";
    scene "a new account for a model that reads less" "5 a codex enter ! right ! enter"
      ~from:nobody_calls_codex;
    scene "a service that is called last" "5 + ! sonnet !"
      ~from:(claude_comes_last Fixture.settings);
    scene "C5 the key this computer has" "5 a deepseek enter ! enter ! u";
    scene "C6 a server of my own"
      "5 a end ! enter ! http://127.0.0.1:8000 tab lab ! enter ! enter ! right right right \
       right ! enter";
    scene "C7 the first account" "5 a ! enter ! esc" ~from:Fixture.blank;
    scene "a server that lists nothing"
      "5 a end enter http://127.0.0.1:8000 enter enter ! my-model ! enter ! 32k enter"
      ~others:{ others with lists = Error error };
    scene "not an address" "5 a end enter 127.0.0.1:8000 enter";
    scene "a device code" "5 a codex down enter" ~others:on_a_page;
    scene "the login fails" "5 a claude down enter code enter" ~others:not_signed_in;
    scene "the end of a login is lost" "5 a claude down enter code enter ! esc"
      ~others:nobody_heard_the_end;
    scene "a login in a terminal" "5 a muse ! enter ! enter ! esc";
    scene "a client that is not here" "5 a grok ! enter";
    scene "the key is refused" "5 a glm enter key enter" ~answers:(Refuses [ Key_refused ]);
    scene "being connected" "5 a glm enter key enter ! esc" ~answers:Keeps_waiting;
    scene "nobody knows whether it was connected" "5 a glm enter key enter ! esc"
      ~answers:Breaks_off;
    scene "connected after the file changed on disk" "5 a glm enter key enter"
      ~from:{ Fixture.settings with file = Unread { revision = "r5"; is_running = true } };
    scene "connected already" "5 a glm enter key enter"
      ~answers:(Refuses [ Already_connected { account = "glm-home" } ]);
    scene "connected and used up" "5 a glm enter key enter"
      ~others:{ others with asked = silent Used_up };
    scene "connected and no answer" "5 a glm enter key enter ! esc"
      ~others:{ others with asked = silent Key_refused };
    scene "nothing like it" "5 a zzz";
    scene "looking for what there is" "5 a" ~others:{ others with looks = Looking };
    scene "could not look" "5 a" ~others:{ others with looks = Cannot_look };
    scene "a login that nobody is on" "5 a ctrl-d ! enter";
    scene "does an answer come" "5 t" ~others:one_of_each;
    scene "still asking" "5 t" ~others:still_asking;
    scene "an answer is lost" "5 t" ~others:cut_off;
    scene "does the account answer" "5 tab down t ! esc";
    scene "sign in again" "5 tab down l ! code enter ! esc";
    scene "a client's key is refused" ("5 ! tab " ^ down 6 ^ " ! d") ~from:goes_by_a_key;
    scene "sign in again at a terminal" ("5 tab " ^ down 6 ^ " ! l ! enter");
    scene "another key" ("5 tab " ^ down 14 ^ " ! l ! key ! enter");
    scene "an account taken out" "5 tab down d ! enter";
    scene "the only account of some steps taken out"
      ("5 tab " ^ down 12 ^ " d ! enter ! enter s y")
      ~answers:(Refuses_once calls_of_glm);
    scene "the steps agreed to were those of before"
      ("5 tab " ^ down 12 ^ " d enter y ! d")
      ~answers:(Refuses_once calls_of_glm) ~elsewhere:(without_first_step "긴 글");
    scene "an account an order cannot go without" ("5 tab " ^ down 15 ^ " d enter")
      ~answers:(Refuses calls_of_the_workshop);
    scene "find more" "5 + grok-9 ! enter ! down ! enter";
    scene "find more and save" "5 + grok-9 enter enter";
    scene "find more is refused" "5 + grok-9 enter"
      ~others:{ others with lists = Ok (Declined [ Key_refused ]) };
    scene "nothing connected yet" "5" ~from:Fixture.blank;
    scene "still reading" "5" ~answers:Silent;
    scene "could not read" "5" ~answers:Broken;
  ]

let () =
  let both f = List.iter f [ Say.Lang_ko; Say.Lang_en ] in
  both (fun lang ->
      List.iter (play first lang)
        [ (70, 20); (80, 24); (100, 28); (120, 36); (140, 40); (200, 50) ]);
  List.iter
    (fun scene -> both (fun lang -> List.iter (play scene lang) [ (80, 24); (120, 36) ]))
    scenes
