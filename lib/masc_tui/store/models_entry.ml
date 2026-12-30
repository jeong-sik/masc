open Masc_tui_core
open Masc_tui_protocol

type fresh = {
  service : string;
  label : string;
  call : Wire_models_write.first_call option;
  suggested : Wire_model_connections.suggestion option;
}

type into = New of fresh | Again of string

type delivery =
  | Ready_for_input
  | Awaiting_admission of Wire_setup_login.setup_login_input
  | Awaiting_delivery
  | Admission_unknown

type login = {
  sequence : int;
  delivery : delivery;
  attempt : int;
  target : Wire_model_login.into;
  started : Wire_setup_login.setup_login_receipt option;
  address : External_url.t option;
  code : string option;
  written : string;
  text : string;
  failed : Say.t option;
}

type way =
  | Key of { text : string; page : External_url.t option; attempt : int option }
  | Command of string
  | Login of login

type t = { into : into; way : way }

let key ~page into = { into; way = Key { text = ""; page; attempt = None } }
let command command into = { into; way = Command command }

let account_target settings name : Wire_model_login.into option =
  let open Option.Syntax in
  let* (shown : Wire_models.t) = settings in
  let* _, account = Models_words.account_named shown name in
  match shown.file with
  | Wire_models.Unread _ | Rejected _ -> None
  | Running | No_model_yet ->
      if String.trim shown.revision = "" then None
      else Some (Wire_model_login.Account { account = name; scope_id = account.scope_id; revision = shown.revision })

let still_selected settings login =
  match login.target with
  | Wire_model_login.New_account _ -> true
  | Account { account; _ } -> account_target settings account = Some login.target

let login ~settings ~attempt into =
  let target =
    match into with
    | New { service; _ } -> Some (Wire_model_login.New_account service)
    | Again name -> account_target settings name
  in
  Option.map
    (fun target ->
      let way =
        Login
          {
            attempt;
            target;
            sequence = 0;
            delivery = Ready_for_input;
            started = None;
            address = None;
            code = None;
            written = "";
            text = "";
            failed = None;
          }
      in
      ({ into; way }, target))
    target

let joining { service; label; call; suggested } way_in : Models_save.joining =
  { connection = { target = Of_service { service; way_in }; call }; label; suggested }

(* {1 Writing} *)

let takes_text t =
  match t.way with
  | Key { attempt; _ } -> Option.is_none attempt
  (* A code is written on the page, not here. *)
  | Login { failed; started; code; _ } ->
      Option.is_none failed && Option.is_some started && Option.is_none code
  | Command _ -> false

let awaits_login t =
  match t.way with
  | Login { text; _ } -> takes_text t && String.equal text ""
  | Key _ | Command _ -> false

let write change t =
  if not (takes_text t) then t
  else
    match t.way with
    | Key key -> { t with way = Key { key with text = change key.text } }
    | Login login -> { t with way = Login { login with text = change login.text } }
    | Command _ -> t

let type_text more = write (fun text -> text ^ more)
let backspace = write Models_words.without_last

(* A key is copied whole, so another one takes the place of what is there. *)
let paste text t =
  match t.way with
  | Key _ -> write (fun _ -> text) t
  | Command _ | Login _ -> type_text text t

let sent attempt t =
  match t.way with
  | Key key -> { t with way = Key { key with attempt } }
  | Command _ | Login _ -> t

let sent_input input login =
  let text = match (input : Wire_setup_login.setup_login_input) with
    | Setup_login_text _ -> ""
    | Setup_login_key _ -> login.text
  in
  { login with text; delivery = Awaiting_admission input; sequence = login.sequence + 1 }

let not_taken (input : Wire_setup_login.setup_login_input) login =
  let login = { login with delivery = Ready_for_input } in
  match input with
  | Setup_login_text text when String.equal login.text "" -> { login with text }
  | Setup_login_text _ | Setup_login_key _ -> login

(* {1 What the server says of a login} *)

let named started login = { login with started = Some started }

(* A client asks its questions in the last lines of its screen. More is kept
   than is shown because many of them are blank. *)
let most_shown = 8
let most_kept = 60

let last_of count lines =
  let extra = List.length lines - count in
  List.filteri (fun index _ -> index >= extra) lines

let is_blank line = String.equal (String.trim line) ""

let lines_of text =
  List.map Text_util.sanitize_literal_line (String.split_on_char '\n' text)

let wrote ~is_screen text login =
  if is_screen && List.for_all is_blank (lines_of text) then login
  else
    let all = if is_screen then text else login.written ^ text in
    let kept = last_of most_kept (String.split_on_char '\n' all) in
    { login with written = String.concat "\n" kept }

let shown login =
  last_of most_shown
    (List.filter (fun line -> not (is_blank line)) (lines_of login.written))

let with_page page t =
  match t.way with
  | Key key -> { t with way = Key { key with page } }
  | Command _ | Login _ -> t

let page_of t =
  match t.way with
  | Key { page; _ } -> page
  | Login { address; _ } -> address
  | Command _ -> None

let page ~address ~code login =
  {
    login with
    address = (match login.address with Some _ -> login.address | None -> address);
    code = (match code with Some _ -> code | None -> login.code);
  }

let failed why login = { login with failed = Some why; text = ""; delivery = Ready_for_input }
