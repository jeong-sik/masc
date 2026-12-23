open Masc_tui_core
open Masc_tui_protocol

type origin = { chosen_in : Models_panel.t option; follows : bool }
type refused = { refusals : Wire_models_answer.refusal list; is_earlier : bool }

type t = {
  settings : Wire_models.t Observed.t;
  read_at : float option;
  wake_at : float option;
  place : Models_place.t;
  panel : Models_panel.t option;
  refused : refused option;
  told : Say.t option;
  save : Models_save.t;
  asked : (Models_save.action * origin) list;
  workspace : Wire_common.workspace_identity option;
}

let empty =
  {
    settings = Observed.unreported;
    read_at = None;
    wake_at = None;
    place = Models_place.start;
    panel = None;
    refused = None;
    told = None;
    save = Models_save.quiet;
    asked = [];
    workspace = None;
  }

let in_workspace (identity : Wire_common.workspace_identity) t =
  let here = Some { identity with instance_id = None } in
  if Option.is_none t.workspace || t.workspace = here then { t with workspace = here }
  else { empty with workspace = here }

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

(* The person goes somewhere else, so no change on its way takes the cursor. *)
let left t =
  let stays (action, origin) = (action, { origin with follows = false }) in
  { t with asked = List.map stays t.asked }

let move by t = in_list (left t) (fun settings -> Models_place.move settings by)
let jump by t = in_list (left t) (fun settings -> Models_place.jump settings by)
let fold folds t = { t with place = { t.place with folds } }

let model_in settings : Models_panel.t -> (string * string) option = function
  | Model choice ->
      Option.map
        (fun line -> ((Models_choice.service_of line).name, Models_choice.model_of line))
        (Models_choice.current settings choice)
  | Keepers _ | Orders _ | Menu _ | Value _ -> None

(* What was refused of one model says nothing of the next one. *)
let show panel t =
  let refused =
    match t.panel, t.refused, Observed.to_option t.settings with
    | Some before, Some { is_earlier = false; _ }, Some settings
      when model_in settings before <> model_in settings panel ->
        None
    | (Some _ | None), (Some _ | None), (Some _ | None) -> t.refused
  in
  { t with panel = Some panel; refused }

let close t = { t with panel = None; refused = None }
let tell told t = { t with told = Some told }
let hush t = { t with told = None }

let over t =
  match t.panel, Observed.to_option t.settings with
  | Some panel, Some ({ services = _ :: _; _ } as settings) -> Some (settings, panel)
  | (Some _ | None), (Some _ | None) -> None

let types_text t =
  match over t with
  | Some (_, (Model _ | Keepers _ | Orders _ | Value _)) -> true
  | Some (_, Menu _) | None -> false

(* {1 Saving} *)

(* What was chosen is not needed any more once it is saved. *)
let still_asked (save : Models_save.t) asked =
  let unsaved = Models_save.unsaved save in
  let kept (action, origin) =
    if List.mem action unsaved then Some (action, origin)
    else
      match save.progress with
      | Settling { action = saved; _ } when saved = action ->
          Some (action, { origin with chosen_in = None })
      | Quiet | Sending _ | Rereading _ | Settling _ | Stopped _ -> None
  in
  List.filter_map kept asked

let hold save t = { t with save; asked = still_asked save t.asked }

(* What a file or an undo brings is not on the screen, so no line has it. *)
let line_refused (settings : Wire_models.t) (action : Models_save.action) ~on refusal =
  match action with
  | Change _ when String.equal settings.revision on -> Models_rows.of_refusal settings refusal
  | Change _ | Take_back | Read_file -> None

let to_correct refusals (panel : Models_panel.t) : Models_panel.t =
  let asks_window =
    List.exists
      (function
        | Wire_models_answer.Unknown_window _ -> true
        | Unknown_service _ | Effort_not_taken _ | Window_too_small _
        | Request_refused _ | Nobody_answers _ | Count_missing _
        | Deadline_missing _ | Limit_missing _ | Answer_form_unstated _
        | Service_does_no_jobs _ | Cannot_judge _ | Reads_no_images _ | Makes_no_images _
        | Accounts_undecided _ | Order_in_use _ | Order_exists _ | Order_absent _
        | Model_in_use _ | Differs_only_in_case _ | Invalid _ ->
            false)
      refusals
  in
  match panel with
  | Model choice when asks_window -> Model (Models_choice.ask choice)
  | Model _ | Keepers _ | Orders _ | Menu _ | Value _ -> panel

(* It is said in the panel the change was chosen in, open again as it was, and
   what waits goes on. A change made with one key stops on the list. *)
let refused settings action refusals ~on t =
  let origin = List.assoc_opt action t.asked in
  let t =
    match origin, List.find_map (line_refused settings action ~on) refusals with
    | Some { follows = true; _ }, Some spot -> stand_on spot t
    | (Some _ | None), (Some _ | None) -> t
  in
  let said_in panel ~is_earlier =
    let save, requests = Models_save.let_go settings t.save in
    let refused = Some { refusals; is_earlier } in
    (hold save { t with panel = Some panel; refused }, requests)
  in
  match t.panel, Option.bind origin (fun origin -> origin.chosen_in) with
  | Some panel, _ -> said_in panel ~is_earlier:true
  | None, Some panel -> said_in (to_correct refusals panel) ~is_earlier:false
  | None, None -> (t, [])

(* What the answer that came just now refuses. *)
let newly_refused (before : Models_save.t) (after : Models_save.t) =
  match before.progress, after.progress with
  | Sending _, Stopped { action; why = Refused { refusals; on } } ->
      Some (action, refusals, on)
  | ( Sending _
    , ( Stopped
          { why = Overtaken | File_changed | Obstacle _ | Not_saved _ | Unknown _; _ }
      | Quiet | Sending _ | Rereading _ | Settling _ ) )
  | ( (Quiet | Rereading _ | Settling _ | Stopped _)
    , (Quiet | Sending _ | Rereading _ | Settling _ | Stopped _) ) ->
      None

(* A job leaves the default order without the models that cannot do its work.
   What goes out then is another change, and it stands for the one that was
   asked for. *)
let passed_on (before : Models_save.t) (after : Models_save.t) asked =
  match before.progress, after.progress with
  | Sending { action = was; _ }, Sending { action = now; _ }
    when not (List.mem_assoc now asked) ->
      List.map
        (fun (action, origin) -> ((if action = was then now else action), origin))
        asked
  | ( (Quiet | Sending _ | Rereading _ | Settling _ | Stopped _)
    , (Quiet | Sending _ | Rereading _ | Settling _ | Stopped _) ) ->
      asked

let on_settings t act =
  match Observed.to_option t.settings with
  | None -> (t, [])
  | Some settings -> (
      let save, requests = act settings t.save in
      let after = hold save { t with asked = passed_on t.save save t.asked } in
      match newly_refused t.save save with
      | None -> (after, requests)
      | Some (action, refusals, on) ->
          let after, more = refused settings action refusals ~on after in
          (after, requests @ more))

let answered answer t = on_settings t (fun settings -> Models_save.answered settings answer)

let ask_from chosen_in action t =
  let asked = (action, { chosen_in; follows = true }) :: t.asked in
  on_settings { t with asked } (fun settings -> Models_save.ask settings action)

let ask action t = ask_from None action t
let save_from panel edit t = ask_from (Some panel) (Change edit) (close t)
let go_on t = on_settings t Models_save.go_on
let let_go t = on_settings t Models_save.let_go
let lost ~reason t = hold (Models_save.lost ~reason t.save) t

(* {1 Reading} *)

let reserve read t = { t with settings = Observed.reserve read t.settings }
let invalidate t = { t with settings = Observed.invalidate t.settings }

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
      let follow = Option.map (Models_panel.follow ~before ~after) in
      let in_origin (action, origin) =
        (action, { origin with chosen_in = follow origin.chosen_in })
      in
      { t with panel = follow t.panel; asked = List.map in_origin t.asked }

let takes_away at : Models_save.action -> bool = function
  | Change edit -> Models_edit.takes_away edit at
  | Take_back -> true
  | Read_file -> false

(* When the person's own change took the step they are on away, its number goes to
   what is left of the list. When somebody else's did, nothing is chosen. *)
let after_own_change ~stood asked t =
  match t.place.row, Option.bind stood Models_rows.step with
  | None, Some at when List.exists (fun (action, _) -> takes_away at action) asked ->
      stand_on (Number { owner = at.owner; step = at.step }) t
  | (Some _ | None), (Some _ | None) -> t

let arrived ~now ~observed_at settings t =
  let t = follow ~after:settings t in
  let asked = t.asked and stood = t.place.row in
  let before = Observed.to_option t.settings in
  let t =
    after_own_change ~stood asked
      {
        t with
        place = Models_place.settle ~before settings t.place;
        settings = Observed.settle (Observed.answer ~observed_at settings) t.settings;
        read_at = Some now;
        wake_at = first_return ~now settings;
      }
  in
  let save, requests, landed = Models_save.read settings t.save in
  let t = hold save t in
  let follows action =
    match List.assoc_opt action asked with Some { follows; _ } -> follows | None -> false
  in
  match landed with
  | Some (Change edit as action) when follows action ->
      let spot = Models_rows.of_edit settings edit in
      (Option.fold ~none:t ~some:(fun spot -> stand_on spot t) spot, requests)
  | Some (Change _ | Take_back | Read_file) | None -> (t, requests)

let failed failure t =
  hold
    (Models_save.read_failed t.save)
    { t with settings = Observed.settle (Observed.answer_failed failure) t.settings }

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
