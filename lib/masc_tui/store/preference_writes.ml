open Masc_tui_core
open Masc_tui_protocol

type submission = { id : int; change : Wire_config.tui_preference_change }

type confirmation = {
  disk_unconfirmed : bool;
  lock_unconfirmed : bool;
}

type board_preview = No_preview | Saving of Wire_board.board_sort | Local_choice
type preview = {
  prior_theme : Theme.preset option;
  prior_language : Say.lang option;
  board : board_preview;
}

let no_preview = { prior_theme = None; prior_language = None; board = No_preview }

type t = {
  preview : preview;
  generation : int;
  active : submission option;
  waiting : Wire_config.tui_preference_change list;
  expected : Wire_config.tui_preference_change list;
  confirmation : confirmation;
}

let clean = { disk_unconfirmed = false; lock_unconfirmed = false }
let empty = { preview = no_preview; generation = 0; active = None; waiting = []; expected = []; confirmation = clean }
let busy t = Option.is_some t.active
let generation t = t.generation
let accepts_read ~generation t = not (busy t) && Int.equal generation t.generation

let field = function
  | Wire_config.Pref_theme _ -> `Theme
  | Pref_language _ -> `Language
  | Pref_board_sort _ -> `Board_sort

let latest change changes =
  List.filter (fun other -> field change <> field other) changes @ [ change ]

let start change t =
  let id = t.generation + 1 in
  let active = { id; change } in
  { t with generation = id; active = Some active }, active

let choose_local_sort t = { t with preview = { t.preview with board = Local_choice } }

let choose ~theme ~lang ~sort change t =
  (* Preserve the value from before the first step. A recovery read may
     find an unset key, even after several edits to the same field. *)
  let keep first value = match first with Some _ -> first | None -> Some value in
  let preview = match change with
    | Wire_config.Pref_theme _ ->
        { t.preview with prior_theme = keep t.preview.prior_theme theme }
    | Pref_language _ ->
        { t.preview with prior_language = keep t.preview.prior_language lang }
    | Pref_board_sort _ ->
        match t.preview.board with
        | Saving _ -> t.preview
        | No_preview | Local_choice -> { t.preview with board = Saving sort }
  in
  let t = { t with preview } in
  if busy t then { t with waiting = latest change t.waiting }, None
  else
    let t, request = start change t in
    t, Some request

type 'error step =
  | Send of submission
  | Confirmed of confirmation
  | Unconfirmed of { error : 'error; unsent : bool }

let record previous receipt =
  let disk, locks =
    match receipt with
    | Wire_config.Preference_committed commit ->
        let disk = match commit.durability with
          | Runtime_commit_wire.Durable -> false
          | Durability_unconfirmed _ -> true
        in
        disk, commit.lock_warnings
    | Preference_unchanged { warnings; _ } -> false, warnings
  in
  { disk_unconfirmed = previous.disk_unconfirmed || disk;
    lock_unconfirmed = previous.lock_unconfirmed || not (List.is_empty locks) }

let settle submission result t =
  match t.active with
  | None -> None
  | Some active when not (Int.equal submission.id active.id) -> None
  | Some active ->
      (* A GET started while this POST was running may have read the file
         before it changed. Its answer no longer owns the preference view. *)
      let generation = t.generation + 1 in
      match result with
      | Error error ->
          Some ({ empty with generation; preview = t.preview },
                Unconfirmed { error; unsent = not (List.is_empty t.waiting) })
      | Ok receipt ->
          let confirmation = record t.confirmation receipt in
          let expected = latest active.change t.expected in
          match t.waiting with
          | [] -> Some ({ empty with generation; expected; preview = t.preview }, Confirmed confirmation)
          | change :: waiting ->
              let t, request = start change { t with waiting; confirmation; expected } in
              Some (t, Send request)

let observe (prefs : Wire_config.tui_preferences) t =
  let matches = function
    | Wire_config.Pref_theme theme -> Option.equal String.equal theme prefs.theme
    | Pref_language lang -> Option.equal Say.equal_lang (Some lang) prefs.language
    | Pref_board_sort sort -> Option.equal String.equal (Some sort) prefs.board_sort
  in
  { t with expected = []; preview = no_preview }, List.for_all matches t.expected, t.preview
