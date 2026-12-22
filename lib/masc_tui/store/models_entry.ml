open Masc_tui_core
open Masc_tui_protocol

type fresh = {
  service : string;
  label : string;
  call : Wire_models_write.first_call option;
  suggested : Wire_model_connections.suggestion option;
}

type into = New of fresh | Again of string

type login = {
  attempt : int;
  id : string option;
  address : string option;
  code : string option;
  written : string;
  text : string;
  failed : Say.t option;
}

type way =
  | Key of { text : string; page : string option; is_sent : bool }
  | Command of string
  | Login of login

type t = { into : into; way : way }

let key ~page into = { into; way = Key { text = ""; page; is_sent = false } }
let command command into = { into; way = Command command }

let login ~attempt into =
  {
    into;
    way =
      Login
        {
          attempt;
          id = None;
          address = None;
          code = None;
          written = "";
          text = "";
          failed = None;
        };
  }

let joining { service; label; call; suggested } way_in : Models_save.joining =
  { connection = { target = Of_service { service; way_in }; call }; label; suggested }

(* {1 Writing} *)

let takes_text t =
  match t.way with
  | Key { is_sent; _ } -> not is_sent
  | Login { failed; id; _ } -> Option.is_none failed && Option.is_some id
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
let without_text = write (fun _ -> "")

let sent is_sent t =
  match t.way with
  | Key key -> { t with way = Key { key with is_sent } }
  | Command _ | Login _ -> t

(* {1 What the server says of a login} *)

let named id login = { login with id = Some id }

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

let failed why login = { login with failed = Some why; text = "" }
