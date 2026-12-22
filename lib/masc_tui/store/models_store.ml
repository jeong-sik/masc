open Masc_tui_core
open Masc_tui_protocol

type t = {
  settings : Wire_models.t Observed.t;
  read_at : float option;
  wake_at : float option;
  folds : Models_rows.folds;
  row : Models_rows.t option;
  index : int;
  panel : Models_panel.t option;
  told : Say.t option;
  save : Models_save.t;
  sent_from : Models_panel.t option;
}

let empty =
  {
    settings = Observed.unreported;
    read_at = None;
    wake_at = None;
    folds = Models_rows.folded;
    row = None;
    index = 0;
    panel = None;
    told = None;
    save = Models_save.quiet;
    sent_from = None;
  }

(* {1 Where the person is} *)

let rows t =
  match Observed.to_option t.settings with
  | None -> []
  | Some settings -> Models_rows.list t.folds settings

let at index t =
  let rows = rows t in
  let index = Int.max 0 (Int.min (List.length rows - 1) index) in
  { t with row = List.nth_opt rows index; index }

(* Where a line that is gone was: on the one that took its place, or on the one
   before when the next part of the screen starts there. *)
let where_it_was row index rows =
  let is_in_its_part other = Models_rows.section other = Models_rows.section row in
  let before = List.rev (List.take (index + 1) rows) in
  Option.fold ~none:index
    ~some:(fun back -> List.length before - 1 - back)
    (List.find_index is_in_its_part before)

let settle t =
  let rows = rows t in
  match t.row with
  | None -> at (Option.value ~default:0 (Models_rows.first Orders rows)) t
  | Some row -> (
      match List.find_index (Models_rows.equal row) rows with
      | Some index -> { t with index }
      | None -> at (where_it_was row t.index rows) t)

let is_shown t row = List.exists (Models_rows.equal row) (rows t)

(* An order nobody uses yet is folded away, so the fold is opened for it. *)
let stand_on row t =
  let opened = { t with folds = { t.folds with unused = true } } in
  let t = if is_shown t row || not (is_shown opened row) then t else opened in
  match Models_rows.nearest (rows t) row with
  | None -> t
  | Some row -> settle { t with row = Some row }

let move by t = at (t.index + by) t

let jump by t =
  let rows = rows t in
  let starts =
    List.filter_map
      (fun section ->
        Option.map (fun index -> (section, index)) (Models_rows.first section rows))
      [ Models_rows.Orders; Accounts; Jobs ]
  in
  let count = List.length starts in
  let here (section, _) = Option.map Models_rows.section t.row = Some section in
  match List.find_index here starts with
  | None -> t
  | Some index ->
      let next = (((index + by) mod count) + count) mod count in
      Option.fold ~none:t ~some:(fun (_, index) -> at index t) (List.nth_opt starts next)

let fold folds t = settle { t with folds }
let show panel t = { t with panel = Some panel }
let close t = { t with panel = None }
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

(* The line a refusal names, and the panel it was chosen in, as it was. *)
let refused settings refusals t =
  let t =
    match List.find_map (Models_rows.of_refusal settings) refusals with
    | None -> t
    | Some row -> stand_on row t
  in
  let asks_window =
    List.exists
      (function
        | Wire_models_answer.Unknown_window _ -> true
        | Unknown_service _ | Effort_not_taken _ | Window_too_small _
        | Request_refused _ | Nobody_answers _ | Count_missing _
        | Deadline_missing _ | Limit_missing _ | Answer_form_unstated _ | Service_does_no_jobs _
        | Cannot_judge _ | Reads_no_images _ | Makes_no_images _
        | Accounts_undecided _ | Order_in_use _ | Order_exists _ | Order_absent _
        | Model_in_use _ | Already_connected _ | Login_not_finished
        | Not_on_this_computer _ | Not_a_key | Key_refused | Not_a_model_server _
        | Invalid _ ->
            false)
      refusals
  in
  let reopened =
    match t.sent_from with
    | Some (Model choice) when asks_window -> Some (Models_panel.Model (Models_choice.ask choice))
    | Some (Model _ | Keepers _ | Orders _ | Menu _ | Value _) | None -> t.sent_from
  in
  { t with panel = (match t.panel with Some _ -> t.panel | None -> reopened) }

let with_save settings (save, requests) t =
  let t = { t with save } in
  let t =
    match save.Models_save.progress with
    | Stopped { why = Refused refusals; _ } -> refused settings refusals t
    | Stopped
        { why = Overtaken | File_changed | Obstacle _ | Not_saved _ | Unknown _; _ }
    | Quiet | Sending _ | Rereading _ | Settling _ ->
        t
  in
  (t, requests)

let on_settings t act =
  match Observed.to_option t.settings with
  | None -> (t, [])
  | Some settings -> with_save settings (act settings t.save) t

let answered answer t =
  on_settings t (fun settings -> Models_save.answered settings answer)

let ask action t =
  on_settings { t with sent_from = None } (fun settings ->
      Models_save.ask settings action)

let save_from panel edit t =
  on_settings { t with panel = None; sent_from = Some panel } (fun settings ->
      Models_save.ask settings (Change edit))

let go_on t = on_settings t Models_save.go_on
let let_go t = { t with save = Models_save.let_go t.save }
let lost ~reason t = { t with save = Models_save.lost ~reason t.save }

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

(* The save whose settings these are, when they are. *)
let landed (before : Models_save.t) (after : Models_save.t) =
  match before.progress, after.progress with
  | Settling { on; _ }, Settling { on = still; _ } when String.equal on still -> None
  | Settling { action = Change edit; _ }, (Quiet | Sending _ | Rereading _ | Settling _ | Stopped _) ->
      Some edit
  | ( (Settling { action = Take_back | Read_file; _ } | Quiet | Sending _ | Rereading _ | Stopped _)
    , (Quiet | Sending _ | Rereading _ | Settling _ | Stopped _) ) ->
      None

let arrived ~now ~observed_at settings t =
  let panel =
    match Observed.to_option t.settings with
    | None -> t.panel
    | Some before -> Option.map (Models_panel.follow ~before ~after:settings) t.panel
  in
  let earlier = t.save in
  let t =
    settle
      {
        t with
        panel;
        settings = Observed.settle (Observed.answer ~observed_at settings) t.settings;
        read_at = Some now;
        wake_at = first_return ~now settings;
      }
  in
  let t, requests = on_settings t Models_save.read in
  let landing =
    Option.bind (landed earlier t.save) (Models_rows.of_edit settings)
  in
  (Option.fold ~none:t ~some:(fun row -> stand_on row t) landing, requests)

let failed failure t =
  {
    t with
    settings = Observed.settle (Observed.answer_failed failure) t.settings;
    save = Models_save.read_failed t.save;
  }

let due ~now t =
  match t.wake_at with
  | Some at when at <= now -> Some (invalidate { t with wake_at = None })
  | Some _ | None -> None
