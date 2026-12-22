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
  numbered : int;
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
    numbered = 0;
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

(* An order nobody uses yet is folded away, and so is an account that is off.
   The fold is opened for it. *)
let stand_on row t =
  let unfolded folds = { t with folds } in
  let t =
    Option.value ~default:t
      (List.find_opt
         (fun t -> is_shown t row)
         [
           t;
           unfolded { t.folds with unused = true };
           unfolded { t.folds with off = true };
         ])
  in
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

(* The others are about something in the list. *)
let stands_alone : Models_panel.t -> bool = function
  | Connect _ | Get_in _ | Remove_login _ -> true
  | Model _ | Keepers _ | Orders _ | Menu _ | Value _ | Check _ | Disconnect _ -> false

let over t =
  match t.panel, Observed.to_option t.settings with
  | Some panel, Some settings when settings.services <> [] || stands_alone panel ->
      Some (settings, panel)
  | (Some _ | None), (Some _ | None) -> None

let is_open_to holds t =
  Option.fold ~none:false ~some:(fun (_, panel) -> holds panel) (over t)

let types_text = is_open_to Models_panel.takes_text
let awaits_login = is_open_to Models_panel.awaits_login

(* {1 Saving} *)

(* The panel a change was refused in is open again, over the line the refusal
   names. *)
let refused settings refusals t =
  let on_its_line t =
    Option.fold ~none:t
      ~some:(fun row -> stand_on row t)
      (List.find_map (Models_rows.of_refusal settings) refusals)
  in
  match t.panel, Option.map (Models_reopen.after refusals) t.sent_from with
  | Some _, _ | None, None -> on_its_line t
  | None, Some (As_it_was panel) -> { (on_its_line t) with panel = Some panel }
  | None, Some (Asking panel) ->
      { t with panel = Some panel; save = Models_save.let_go t.save }

let with_save settings ((save : Models_save.t), requests) t =
  let t = { t with save } in
  let t =
    match save.progress, save.waiting with
    | Stopped { why = Refused refusals; _ }, _ -> refused settings refusals t
    (* Nothing on its way can be refused, and the window can hold a key. *)
    | (Quiet | Settling _), [] -> { t with sent_from = None }
    | ( Stopped
          { why = Overtaken | File_changed | Obstacle _ | Not_saved _ | Unknown _; _ }
      , _ )
    | (Sending _ | Rereading _), _
    | (Quiet | Settling _), _ :: _ ->
        t
  in
  (t, List.map (fun request -> Models_request.Settings request) requests)

let on_settings t act =
  match Observed.to_option t.settings with
  | None -> (t, [])
  | Some settings -> with_save settings (act settings t.save) t

let answered answer t =
  on_settings t (fun settings -> Models_save.answered settings answer)

let ask action t =
  on_settings { t with sent_from = None } (fun settings ->
      Models_save.ask settings action)

let ask_from sent_from action t =
  on_settings { t with panel = None; sent_from } (fun settings ->
      Models_save.ask settings action)

let go_on t = on_settings t Models_save.go_on
let let_go t = { t with save = Models_save.let_go t.save }
let lost ~reason t = { t with save = Models_save.lost ~reason t.save }

let try_out since about t =
  match Observed.to_option t.settings with
  | None -> (t, [])
  | Some settings ->
      let steps = Models_check.specs settings since about in
      let attempt = t.numbered + 1 in
      let check = Models_check.start ~attempt since about steps in
      ( { t with numbered = attempt; panel = Some (Check check) }
      , if steps = [] then [] else [ Models_request.Ask { attempt; steps } ] )

let sign_in into ~behind t =
  let attempt = t.numbered + 1 in
  let entry = Models_entry.login ~attempt into in
  let into : Wire_model_login.into =
    match into with
    | New { service; _ } -> New_account service
    | Again account -> Account account
  in
  ( { t with numbered = attempt; panel = Some (Get_in { entry; behind }) }
  , [ Models_request.Sign_in { attempt; into } ] )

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

type landed =
  | Changed of Models_edit.t
  | Joined of Models_save.joining * Wire_models_answer.connected

(* The save whose settings these are, when they are. *)
let landed (before : Models_save.t) (after : Models_save.t) =
  match before.progress, after.progress with
  | Settling { on; _ }, Settling { on = still; _ } when String.equal on still -> None
  | Settling { action = Change edit; _ }, (Quiet | Sending _ | Rereading _ | Settling _ | Stopped _) ->
      Some (Changed edit)
  | ( Settling { action = Connect joining; connected = Some connected; _ }
    , (Quiet | Sending _ | Rereading _ | Settling _ | Stopped _) ) ->
      Some (Joined (joining, connected))
  | ( ( Settling { action = Connect _; connected = None; _ }
      | Settling { action = Take_back | Read_file; _ }
      | Quiet | Sending _ | Rereading _ | Stopped _ )
    , (Quiet | Sending _ | Rereading _ | Settling _ | Stopped _) ) ->
      None

let joined settings ({ suggested; _ } : Models_save.joining)
    ({ account; places } : Wire_models_answer.connected) t =
  let t =
    match Models_words.account_named settings account with
    | None -> t
    | Some (service, _) -> stand_on (Account { service = service.name; account }) t
  in
  match t.panel with
  | Some _ -> (t, [])
  | None -> try_out (Connected { suggested; places }) (Account account) t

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
  match landed earlier t.save with
  | None -> (t, requests)
  | Some (Changed edit) ->
      let row = Models_rows.of_edit settings edit in
      (Option.fold ~none:t ~some:(fun row -> stand_on row t) row, requests)
  | Some (Joined (joining, connected)) ->
      let t, asks = joined settings joining connected t in
      (t, requests @ asks)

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
