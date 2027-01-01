open Masc_tui_core
open Masc_tui_protocol

type setback = { what : Models_setback.t; is_earlier : bool }
type connected = {
  account : string;
  target : [ `Service of string | `Label of string ];
  saved_as : string;
  places : Wire_models_answer.places;
  put : Models_save.put;
  suggested : Wire_model_connections.suggestion option;
}

type t = {
  settings : Wire_models.t Observed.t;
  settings_generation : int;
  pending_settings_generation : int option;
  read_at : float option;
  wake_at : float option;
  place : Models_place.t;
  panel : Models_panel.t option;
  setback : setback option;
  told : Say.t option;
  save : Models_save.t;
  asked : Models_asked.t;
  unseen : connected option;
  key_revision_check : (int * string) option;
  numbered : int;
  workspace : Wire_common.workspace_identity option;
}

let empty =
  {
    settings = Observed.unreported;
    settings_generation = 0;
    pending_settings_generation = None;
    read_at = None;
    wake_at = None;
    place = Models_place.start;
    panel = None;
    setback = None;
    told = None;
    save = Models_save.quiet;
    asked = [];
    unseen = None;
    key_revision_check = None;
    numbered = 0;
    workspace = None;
  }

let in_workspace (identity : Wire_common.workspace_identity) t =
  let here = Some { identity with instance_id = None } in
  if Option.is_none t.workspace || t.workspace = here then { t with workspace = here }
  else
    { empty with workspace = here; numbered = t.numbered;
      settings_generation = t.settings_generation + 1 }

(* {1 Where the person is} *)

let in_list t change =
  match Observed.to_option t.settings with
  | None -> t
  | Some settings -> { t with place = change settings t.place }

let rows t =
  match Observed.to_option t.settings with
  | None -> []
  | Some settings -> Models_place.rows settings t.place

let near t =
  Option.bind (Observed.to_option t.settings) (fun settings ->
      Models_place.near settings t.place)

let stand_on spot t =
  in_list t (fun settings -> Models_place.stand_on settings spot)

let left t = { t with asked = Models_asked.left_behind t.asked }
let move by t = in_list (left t) (fun settings -> Models_place.move settings by)
let jump by t = in_list (left t) (fun settings -> Models_place.jump settings by)
let go_to spot t = stand_on spot (left t)
let next spots t = in_list (left t) (fun settings -> Models_place.next settings spots)
let fold folds t = { t with place = { t.place with folds } }
let show panel t = { t with panel = Some panel; setback = None }

let model_in settings : Models_panel.t -> (string * string) option = function
  | Model choice ->
      Option.map
        (fun line -> ((Models_items.service_of line).name, Models_items.model_of line))
        (Models_choice.current settings choice)
  | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Connect _ | Get_in _ | Joining _ | Check _
  | Disconnect _ | Remove_login _ ->
      None

(* What was refused of one model says nothing of the next one. *)
let change panel t =
  let setback =
    match t.panel, t.setback, Observed.to_option t.settings with
    | Some before, Some { is_earlier = false; _ }, Some settings
      when model_in settings before <> model_in settings panel ->
        None
    | (Some _ | None), (Some _ | None), (Some _ | None) -> t.setback
  in
  { t with panel = Some panel; setback }

let close t = { t with panel = None; setback = None }
let tell told t = { t with told = Some told }
let hush t = { t with told = None }

let over t =
  match t.panel, Observed.to_option t.settings with
  | Some panel, Some settings -> Some (settings, panel)
  | (Some _ | None), (Some _ | None) -> None

let panel_is holds t =
  Option.fold ~none:false ~some:(fun (_, panel) -> holds panel) (over t)

let types_text = panel_is Models_panel.takes_text
let awaits_login = panel_is Models_panel.awaits_login

(* {1 Saving} *)

(* The window that waits for an account closes with the last that is done for it. *)
let hold save t =
  let t = { t with save; asked = Models_asked.still_asked save t.asked } in
  let is_done joining =
    Option.is_none (Models_asked.origin_of (Connect joining) t.asked)
  in
  match Option.bind t.panel Models_panel.joining with
  | Some joining when is_done joining -> close t
  | Some _ | None -> t

let to_server = List.map (fun request -> Models_request.Settings request)

(* What a file or an undo brings is not on the screen, so no line has it. *)
let line_refused (settings : Wire_models.t) (action : Models_save.action) ~on refusal =
  match action with
  | (Change _ | Connect _) when String.equal settings.revision on ->
      Models_rows.of_refusal settings refusal
  | Change _ | Connect _ | Go _ | Read_file -> None

(* What a panel that opens by itself has to ask for. *)
let fills : Models_panel.t -> Models_request.t list = function
  | Connect (Reading _) -> [ Connections ]
  | Connect (Unread _ | Open _)
  | Model _ | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Get_in _ | Joining _ | Check _
  | Disconnect _ | Remove_login _ ->
      []

(* It is said in the panel it was chosen in, open again as it was, or the panel asks
   about it itself. A window that only waits gives way to it, and any other says it
   too. A change made with one key stops on the list. *)
let said_where_chosen (settings : Wire_models.t) (action, what) t =
  let origin = Models_asked.origin_of action t.asked in
  let refusals, is_of_now, spot =
    match Models_setback.refused what with
    | Some { refusals; on } ->
        ( refusals
        , String.equal settings.revision on
        , List.find_map (line_refused settings action ~on) refusals )
    | None -> ([], true, None)
  in
  let at_its_line t =
    match origin, spot with
    | Some { follows = true; _ }, Some spot -> stand_on spot t
    | (Some _ | None), (Some _ | None) -> t
  in
  let opened panel setback t =
    ( hold (Models_save.put_down t.save) { t with panel = Some panel; setback }
    , fills panel )
  in
  let said ~is_earlier = Some { what; is_earlier } in
  match t.panel, Option.bind origin (fun (o : Models_asked.origin) -> o.chosen_in) with
  | Some panel, _ when Option.is_none (Models_panel.joining panel) ->
      let t, _ = opened panel (said ~is_earlier:true) (at_its_line t) in
      (t, [])
  | (Some _ | None), None -> (at_its_line t, [])
  | (Some _ | None), Some panel -> (
      match Models_reopen.after ~is_of_now refusals panel with
      | As_it_was panel -> opened panel (said ~is_earlier:false) (at_its_line t)
      | Asking panel -> opened panel None t)

(* The save after an answer or a read. What waits goes on. *)
let goes_on settings (save, requests) t =
  let earlier = t.save in
  let t = hold save t in
  let t, asks =
    match Models_setback.newly earlier save with
    | None -> (t, [])
    | Some setback -> said_where_chosen settings setback t
  in
  let save, more = Models_save.resume settings t.save in
  (hold save t, to_server (requests @ more) @ asks)

let on_settings t act =
  match Observed.to_option t.settings with
  | None -> (t, [])
  | Some settings -> goes_on settings (act settings t.save) t

let revision_conflict t =
  { t with
    settings = Observed.invalidate t.settings;
    settings_generation = t.settings_generation + 1;
    panel = Option.map Models_panel.retire_listings t.panel;
    save = Models_save.retire_listings t.save;
    asked = Models_asked.retire_listings t.asked }

let answered answer t =
  let t =
    match answer with
    | Ok Wire_models_answer.Revision_conflict -> (
        match t.save.progress with
        | Sending _ -> revision_conflict t
        | Quiet | Rereading _ | Settling _ | Stopped _ | Unanswered _ -> t)
    | Ok (Saved _ | Refused _) | Error _ -> t
  in
  on_settings t (fun settings -> Models_save.answered settings answer)

let sent chosen_in action t =
  let asked = Models_asked.add chosen_in action t.asked in
  on_settings { t with asked; unseen = None } (fun settings ->
      Models_save.ask settings action)

let ask action = sent None action

let ask_from chosen_in (action : Models_save.action) t =
  let t =
    match action with
    | Connect joining -> show (Joining joining) t
    | Change _ | Go _ | Read_file -> close t
  in
  sent chosen_in action t

let read_in t =
  let save, requests = Models_save.read_in t.save in
  ({ t with save }, to_server requests)

let go_on t = on_settings t Models_save.go_on
let let_go t = on_settings t Models_save.let_go

(* {1 Asking for an answer} *)

let number t =
  let attempt = t.numbered + 1 in
  (attempt, { t with numbered = attempt })

let waiting_for_file (settings : Wire_models.t) =
  match settings.file with
  | Unread _ -> true
  | Running | Rejected _ | No_model_yet -> false

let try_out since about t =
  match Observed.to_option t.settings with
  | None -> (t, [])
  | Some settings when waiting_for_file settings ->
      let why =
        Say.make ~ko:"바뀐 설정 파일을 읽은 다음에 연결을 테스트하세요."
          ~en:"Load the changed settings file before testing a connection."
      in
      (tell why t, [])
  | Some settings ->
      let steps = Models_check.specs settings since about in
      let attempt, t = number t in
      let check = Models_check.start ~settings ~attempt since about steps in
      ( show (Check check) t
      , if steps = [] then []
        else [ Models_request.Ask { attempt; revision = check.revision; steps } ] )

let sign_in into ~behind t =
  let attempt, t = number t in
  match Models_entry.login ~settings:(Observed.to_option t.settings) ~attempt into with
  | None ->
      let changed =
        Say.make ~ko:"계정 설정을 확인할 수 없어 로그인을 시작하지 않았습니다."
          ~en:"Could not confirm the account settings. Sign-in did not start."
      in
      (tell changed (close t), [ Models_request.Settings Read ])
  | Some (entry, into) ->
      (show (Get_in { entry; behind }) t, [ Models_request.Sign_in { attempt; into } ])

(* {1 Reading} *)

let key_revision_check pending t = { t with key_revision_check = pending }

let reserve ~generation read t =
  let settings =
    match t.pending_settings_generation with
    | Some pending when pending <> generation -> Observed.supersede read t.settings
    | Some _ | None -> Observed.reserve read t.settings
  in
  { t with settings; pending_settings_generation = Some generation }

let discard_settings_reply ~generation t =
  if t.pending_settings_generation <> Some generation then t
  else
    let settings =
      match t.settings with
      | Value { data; observed_at; freshness; reading = Reading _ } ->
          (* A notice may have invalidated the newer answer while the older
             request was still in flight. Retire only that request. *)
          let kept = Observed.known ~observed_at data in
          (match freshness with Fresh -> kept | Stale -> Observed.invalidate kept)
      | Value { reading = (Idle | Read_failed _); _ } | Absent | Unreported | Failed _
      | Loading _ -> t.settings
    in
    { t with settings; pending_settings_generation = None }

let observe_settings ~after_key_save ~observed_at data t =
  let observation = Observed.settle (Observed.answer ~observed_at data) t.settings in
  if after_key_save then
    (* Keep the ordinary request in flight, but its result predates this observation. *)
    let settings =
      match t.settings with
      | Value { reading = Reading read; _ } | Loading read -> Observed.reserve read observation
      | Value { reading = (Idle | Read_failed _); _ } | Absent | Unreported | Failed _ -> observation
    in
    { t with settings; settings_generation = t.settings_generation + 1 }
  else { t with settings = observation; pending_settings_generation = None }

let invalidate t = { t with settings = Observed.invalidate t.settings }

let before_listing t =
  match t.settings with
  | Value { freshness = Stale; reading = Reading _; _ } -> Some (t, [])
  | Value { freshness = Stale; reading = (Idle | Read_failed _); _ } ->
      Some (t, [ Models_request.Settings Read ])
  | Value { freshness = Fresh; _ } | Loading _ | Unreported | Failed _ | Absent -> None

let first_return ~now settings =
  List.fold_left
    (fun first at ->
      match first with
      | Some first when first <= at -> Some first
      | Some _ | None -> if at > now then Some at else first)
    None
    (Models_standing.returns settings)

(* What is open, and what opens again when its change is refused. *)
let follow ~after t =
  match Observed.to_option t.settings with
  | None -> t
  | Some before ->
      {
        t with
        panel = Option.map (Models_panel.follow ~before ~after) t.panel;
        asked = Models_asked.follow ~before ~after t.asked;
      }

(* When the person's own change took the step they are on away, its number goes to
   what is left of the list. When somebody else's did, nothing is chosen. *)
let after_own_change ~stood asked t =
  match t.place.row, Option.bind stood Models_rows.step with
  | None, Some at when Models_asked.take_away at asked ->
      stand_on (Number { owner = at.owner; step = at.step }) t
  | (Some _ | None), (Some _ | None) -> t

(* The account that is connected and not on the screen yet. *)
let connected (save : Models_save.t) =
  match save.progress with
  | Settling
      {
        action = Connect { suggested; connection = { target; _ }; _ };
        joined = Some { account; places; put };
        saved_as;
        _;
      } ->
      let target =
        match target with
        | Of_service { service; _ } -> `Service service
        | At_address { label; _ } -> `Label label
      in
      Some { account; target; suggested; places; put; saved_as }
  | Settling { action = Connect _; joined = None; _ }
  | Settling { action = Change _ | Go _ | Read_file; _ }
  | Quiet | Sending _ | Rereading _ | Stopped _ | Unanswered _ ->
      None

(* A later file may reuse the name. A mismatch ends this attempt, even if the
   old file is restored later. Rechecking then is a decision for the person. *)
let seen settings ~follows { account; target; suggested; places; put; saved_as } t =
  let t = { t with unseen = None } in
  match Models_connect.confirmed settings ~account ~target ~places ~saved_as with
  | None ->
      let why =
        Say.make ~ko:"저장한 계정과 현재 설정을 대조할 수 없어 자동 테스트를 건너뛰었습니다."
          ~en:"The saved account could not be matched to these settings. Automatic test skipped."
      in
      (tell why t, [])
  | Some service -> (
      let row = Models_rows.Account { service = service.name; account } in
      let t = if follows then stand_on (Line row) t else t in
      match t.panel with
      | Some _ -> (t, [])
      | None -> try_out (Connected { suggested; places; put; saved_as }) (Account account) t)

let arrived ?(after_key_save = false) ~now ~observed_at (settings : Wire_models.t) t =
  let t, stop =
    match t.panel with
    | Some (Check check)
      when waiting_for_file settings || not (String.equal settings.revision check.revision) ->
        let stop =
          match check.progress with Asking -> [ Models_request.Hang_up ] | Over | Broken _ -> []
        in
        (close t, stop)
    | Some
        ( Check _ | Model _ | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Connect _
        | Get_in _ | Joining _ | Disconnect _ | Remove_login _ )
    | None -> (t, [])
  in
  let t = follow ~after:settings t in
  let asked = t.asked and stood = t.place.row and earlier = t.save in
  let before = Observed.to_option t.settings in
  let t =
    after_own_change ~stood asked
      {
        (observe_settings ~after_key_save ~observed_at settings t) with
        place = Models_place.settle ~before settings t.place;
        read_at = Some now;
        wake_at = first_return ~now settings;
      }
  in
  (* A second notification during the read leaves even its answer stale.
     Follow changed revisions immediately, but do not publish a held list yet. *)
  let t =
    match t.panel with
    | Some (Model choice) when not (Observed.is_stale t.settings) ->
        change (Model (Models_choice.confirm_listings settings choice)) t
    | Some (Model _ | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Connect _
           | Get_in _ | Joining _ | Check _ | Disconnect _ | Remove_login _)
    | None -> t
  in
  let save, requests, landed = Models_save.read settings t.save in
  let t, requests = goes_on settings (save, requests) t in
  let requests = stop @ requests in
  let then_seen ~follows account =
    let t, asks = seen settings ~follows account t in
    (t, requests @ asks)
  in
  match landed, connected earlier, t.unseen with
  | Some action, Some account, _ -> then_seen ~follows:(Models_asked.follows action asked) account
  | None, _, Some account -> then_seen ~follows:false account
  | Some (Change edit as action), None, _ when Models_asked.follows action asked ->
      let spot = Models_rows.of_edit settings edit in
      (Option.fold ~none:t ~some:(fun spot -> stand_on spot t) spot, requests)
  | Some (Change _ | Connect _ | Go _ | Read_file), None, _ | None, _, None ->
      (t, requests)

(* Nothing was asked for since, so the account waits for the next read. *)
let not_read t =
  match connected t.save, t.save.waiting with
  | (Some _ as unseen), [] -> { t with unseen }
  | Some _, _ :: _ | None, _ -> t

(* Nothing goes on until the settings are read. A window that opens with a list to
   read says why it has none. *)
let stops ~why save t =
  let earlier = t.save in
  let t = hold save (not_read t) in
  match Models_setback.newly earlier save, Observed.to_option t.settings with
  | Some setback, Some settings -> (
      match said_where_chosen settings setback t with
      | t, [] -> t
      | t, _ :: _ -> { t with panel = Option.map (Models_panel.unread ~why) t.panel })
  | (Some _ | None), (Some _ | None) -> t

let failed (failure : Observed.failure) t =
  stops
    ~why:(Say.literal failure.reason)
    (Models_save.read_failed t.save)
    { t with
      settings = Observed.settle (Observed.answer_failed failure) t.settings;
      pending_settings_generation = None }

let lost ~reason t = stops ~why:reason (Models_save.lost ~reason t.save) t

let why_not_read t =
  match t.settings with
  | Value { reading = Read_failed { reason; _ }; _ } -> Some reason
  | Value { reading = Idle | Reading _; _ } | Loading _ | Absent | Unreported | Failed _ ->
      None

let could_not_read t = Option.is_some (why_not_read t)

let due ~now t =
  match t.wake_at with
  | Some at when at <= now -> Some (invalidate { t with wake_at = None })
  | Some _ | None -> None
