open Masc_tui_core
open Masc_tui_protocol

let equal_ask_live_status a b =
  match a, b with
  | Model.Ask_live_open, Model.Ask_live_open
  | Model.Ask_live_in_flight, Model.Ask_live_in_flight
  | Model.Ask_live_closed, Model.Ask_live_closed ->
      true
  | Model.Ask_live_open, (Model.Ask_live_in_flight | Model.Ask_live_closed)
  | Model.Ask_live_in_flight, (Model.Ask_live_open | Model.Ask_live_closed)
  | Model.Ask_live_closed, (Model.Ask_live_open | Model.Ask_live_in_flight) ->
      false

let ask_choice_letters = "abcdefhlmnopqrstuvwxyz"

let ask_choice_hotkey_char idx =
  if idx >= 0 && idx < String.length ask_choice_letters then
    Some ask_choice_letters.[idx]
  else None

let ask_choice_index_of_char ch =
  let len = String.length ask_choice_letters in
  let rec find i =
    if i >= len then None
    else if Char.equal ask_choice_letters.[i] ch then Some i
    else find (i + 1)
  in
  find 0

let empty_ask_question_draft : Model.ask_question_draft =
  {
    Model.mode = Model.Ask_mode_choices [];
    skipped = false;
    free_text = "";
    free_text_cursor = 0;
  }

let ask_modal_rows (q : Wire_approvals.ask_question) : Model.ask_modal_row list =
  let choices = List.mapi (fun i ch -> Model.Ask_row_choice (i, ch)) q.choices in
  let free = if q.allow_free_text then [ Model.Ask_row_free_text ] else [] in
  choices @ free @ [ Model.Ask_row_skip ]

let ask_modal_current_question (modal : Model.ask_modal) : Wire_approvals.ask_question option =
  let n = List.length modal.Model.ask.questions in
  if n <= 0 then None
  else List.nth_opt modal.Model.ask.questions (Text_util.clamp_index n modal.Model.question_idx)

let ask_modal_current_row (modal : Model.ask_modal) : Model.ask_modal_row option =
  match ask_modal_current_question modal with
  | None -> None
  | Some q ->
      let rows = ask_modal_rows q in
      List.nth_opt rows (Text_util.clamp_index (List.length rows) modal.Model.cursor)

let ask_draft_key (modal : Model.ask_modal) (q : Wire_approvals.ask_question) :
    Model.Ask_draft_key.t =
  {
    lane_addon_declaration_id = modal.Model.lane_addon_declaration_id;
    ask_id = modal.Model.ask.ask_id;
    question_id = q.question_id;
  }

let ask_question_draft_for (m : Model.t) (modal : Model.ask_modal)
    (q : Wire_approvals.ask_question) : Model.ask_question_draft =
  match Model.Ask_draft_map.find_opt (ask_draft_key modal q) m.Model.ask_drafts with
  | Some d -> d
  | None -> empty_ask_question_draft

let has_text (d : Model.ask_question_draft) =
  not (String.equal (String.trim d.Model.free_text) "")

let answer_of_draft (d : Model.ask_question_draft) :
    Wire_approvals.ask_response option =
  if d.Model.skipped then Some Wire_approvals.Ask_skipped
  else
    match d.Model.mode with
    | Model.Ask_mode_choices [] -> None
    | Model.Ask_mode_choices picked -> Some (Wire_approvals.Ask_chose picked)
    | Model.Ask_mode_free_text ->
        if has_text d then
          Some (Wire_approvals.Ask_wrote (String.trim d.Model.free_text))
        else None

let ask_question_response (m : Model.t) (modal : Model.ask_modal)
    (q : Wire_approvals.ask_question) : Wire_approvals.ask_response option =
  answer_of_draft (ask_question_draft_for m modal q)

let ask_modal_all_answered (m : Model.t) (modal : Model.ask_modal) =
  modal.Model.ask.questions <> []
  && List.for_all
       (fun q -> Option.is_some (ask_question_response m modal q))
       modal.Model.ask.questions

let ask_modal_build_answers (m : Model.t) (modal : Model.ask_modal) =
  let rec loop idx acc = function
    | [] ->
        if acc = [] then Error 0 else Ok (List.rev acc)
    | (q : Wire_approvals.ask_question) :: rest -> (
        match ask_question_response m modal q with
        | Some resp -> loop (idx + 1) ((q.question_id, resp) :: acc) rest
        | None -> Error idx)
  in
  loop 0 [] modal.Model.ask.questions

let keeper_ask_status (m : Model.t) (ask_id : string) : Model.ask_live_status =
  let attn_id = "ask:" ^ ask_id in
  if Attention.is_in_flight ~id:attn_id m.Model.attention then Model.Ask_live_in_flight
  else
    let open_in_attention =
      List.exists
        (fun (e : Attention.entry) ->
          match e.payload with
          | Attention.Payload_ask a -> (
              String.equal a.ask_id ask_id
              &&
              match a.resolution with
              | Wire_approvals.Ask_open -> true
              | Wire_approvals.Ask_answered _ | Wire_approvals.Ask_withdrawn _ -> false)
          | Attention.Payload_tool_approval _
          | Attention.Payload_gate _
          | Attention.Payload_goal_confirmation _ ->
              false)
        m.Model.attention.items
    in
    if open_in_attention then Model.Ask_live_open
    else Model.Ask_live_closed

(* Each installation chooses its own ask ids. The same id from another
   installation or a Keeper cannot keep this sheet open for submission. *)
let ask_live_status (m : Model.t) (modal : Model.ask_modal) =
  match modal.lane_addon_declaration_id with
  | None -> keeper_ask_status m modal.ask.ask_id
  | Some declaration_id ->
      let matches (row : Wire_lane_addons.lane_addon_ask_row) =
        String.equal row.declaration_id declaration_id
        && String.equal row.ask_id modal.ask.ask_id
      in
      if List.exists matches (Runtime_addons_store.open_lane_addon_asks m.runtime)
      then Model.Ask_live_open
      else Model.Ask_live_closed

let ask_modal_for (ask : Wire_approvals.ask_row) : Model.ask_modal =
  {
    ask;
    Model.lane_addon_declaration_id = None;
    opens_study = false;
    study_notes = [];
    notes_open = false;
    Model.question_idx = 0;
    Model.cursor = 0;
    Model.prompt_scroll = 0;
    Model.editing_free_text = false;
    Model.submitting = false;
    Model.error = None;
  }

let lane_addon_answer_goes_to (asked_for : Wire_lane_addons.lane_addon_ask_keeper) =
  let keeper = asked_for.keeper_name in
  match asked_for.package_only with
  | None ->
      Say.make
        ~ko:(Printf.sprintf "답하면 @%s 에게도 전합니다." keeper)
        ~en:(Printf.sprintf "Your answer also goes to @%s." keeper)
  | Some detail ->
      Say.make
        ~ko:(Printf.sprintf "@%s 대신 묻는 질문이지만 답은 Add-on 에만 갑니다: %s" keeper detail)
        ~en:(Printf.sprintf "Asked for @%s, but your answer goes to the Add-on alone: %s" keeper detail)

let ask_modal_for_lane_addon ~lang (row : Wire_lane_addons.lane_addon_ask_row) : Model.ask_modal =
  let label =
    if String.equal (String.trim row.title) "" then row.declaration_id
    else row.title
  in
  let append context note =
    let message = Say.resolve lang note in
    Some (match context with None -> message | Some text -> text ^ "\n\n" ^ message) in
  let context = match row.study with
    | Some Wire_lane_addons.Study_disabled ->
        append row.context (Say.make
          ~ko:"꺼 둔 퀴즈에도 답을 저장할 수 있어요. 풀이를 받으려면 Add-on에서 다시 켜세요."
          ~en:"You can save an answer while this quiz is off. Enable it in Add-ons to get your results.")
    | Some (Serving _ | Waiting_for_worker) | None -> row.context in
  let ask : Wire_approvals.ask_row =
    {
      ask_id = row.ask_id;
      keeper = label;
      asked_at = row.asked_at;
      context =
        (match row.asked_for with
        | None -> context
        | Some asked_for -> append context (lane_addon_answer_goes_to asked_for));
      questions = row.questions;
      resolution = row.resolution;
      (* An Add-on's question is an Admin's to answer
         ([Rbac_policy.route_access_of_ask_modal]). *)
      viewer_can_answer = false;
    }
  in
  { (ask_modal_for ask) with
    Model.lane_addon_declaration_id = Some row.declaration_id;
    study_notes = row.study_notes;
    opens_study = Option.is_some row.study }

(* Shows [modal] and changes the answer to its question. *)
let with_current_ask_draft f (m : Model.t) (modal : Model.ask_modal) : Model.t =
  let m = { m with Model.ask_modal = Some modal } in
  match ask_modal_current_question modal with
  | None -> m
  | Some q ->
      let draft = f q (ask_question_draft_for m modal q) in
      {
        m with
        Model.ask_drafts =
          Model.Ask_draft_map.add (ask_draft_key modal q) draft m.Model.ask_drafts;
      }

let forget_ask ~lane_addon_declaration_id ~ask_id (m : Model.t) : Model.t =
  let is_of_ask (key : Model.Ask_draft_key.t) =
    String.equal key.ask_id ask_id
    && Option.equal String.equal key.lane_addon_declaration_id
         lane_addon_declaration_id
  in
  {
    m with
    Model.ask_drafts =
      Model.Ask_draft_map.filter
        (fun key _ -> not (is_of_ask key))
        m.Model.ask_drafts;
  }

let ask_modal_set_cursor idx (modal : Model.ask_modal) : Model.ask_modal =
  match ask_modal_current_question modal with
  | None -> modal
  | Some q ->
      let rows = ask_modal_rows q in
      let clamped = Text_util.clamp_index (List.length rows) idx in
      let editing_free_text =
        modal.Model.editing_free_text
        &&
        match List.nth_opt rows clamped with
        | Some Model.Ask_row_free_text -> q.allow_free_text
        | Some (Model.Ask_row_choice _ | Model.Ask_row_skip) | None -> false
      in
      { modal with Model.cursor = clamped; editing_free_text }

let ask_modal_move_cursor ~delta (modal : Model.ask_modal) : Model.ask_modal =
  ask_modal_set_cursor (modal.Model.cursor + delta) modal

let ask_modal_scroll_prompt ?max_scroll ~delta (modal : Model.ask_modal) : Model.ask_modal =
  let raw = Int.max 0 (modal.Model.prompt_scroll + delta) in
  let prompt_scroll =
    match max_scroll with
    | Some hi -> Int.min (Int.max 0 hi) raw
    | None -> raw
  in
  { modal with Model.prompt_scroll }

let prompt_markdown ~compact (ask : Wire_approvals.ask_row)
    (q : Wire_approvals.ask_question) : string =
  let ctx_opt =
    match ask.context with
    | Some c ->
        let t = String.trim c in
        if String.equal t "" then None else Some t
    | None -> None
  in
  let hdr = String.trim q.header in
  let pr = String.trim q.prompt in
  if compact then
    let head_line =
      if String.equal hdr "" then pr
      else if String.equal pr "" then Printf.sprintf "**%s**" hdr
      else Printf.sprintf "**%s** — %s" hdr pr
    in
    match ctx_opt with
    | Some c -> head_line ^ "\n" ^ c
    | None -> head_line
  else
    let main =
      if String.equal hdr "" then pr
      else if String.equal pr "" then Printf.sprintf "**%s**" hdr
      else Printf.sprintf "**%s**\n%s" hdr pr
    in
    match ctx_opt with
    | Some c -> main ^ "\n\n> " ^ c
    | None -> main

(* A quotation can itself be Markdown. Render it as text, including links
   and backticks, without turning it into terminal actions. *)
let literal text =
  let out = Buffer.create (String.length text) in
  String.iter (fun ch ->
      (match ch with
       | '!' .. '/' | ':' .. '@' | '[' .. '`' | '{' .. '~' -> Buffer.add_char out '\\'
       | _ -> ());
      Buffer.add_char out ch) (Text_util.sanitize_literal_line text);
  Buffer.contents out

let ask_modal_prompt_markdown ~lang ~compact (modal : Model.ask_modal) q =
  let prompt = prompt_markdown ~compact modal.ask q in
  match modal.study_notes with
  | [] -> prompt
  | notes ->
    let say ko en = Say.resolve lang (Say.make ~ko ~en) in
    let topics = List.map (fun (n : Shared_types.Study_notes.t) -> n.topic) notes |> Text_util.unique_strings in
    let scope = say "시험 범위" "Scope" ^ " · " ^ String.concat " / " (List.map literal topics) in
    if not modal.notes_open then prompt ^ "\n\n" ^ scope
    else
      let section (n : Shared_types.Study_notes.t) =
        let heading = "**" ^ literal n.topic ^ "**" in
        let quotes = List.map (fun quote -> "> " ^ literal quote) n.quotes in
        String.concat "\n\n" (heading :: literal n.summary :: quotes) in
      let current, others = List.partition (fun (n : Shared_types.Study_notes.t) ->
          String.equal n.question_id q.question_id) notes in
      String.concat "\n\n" (List.map section current @ [ prompt; scope ] @ List.map section others)

let ask_modal_select_question (m : Model.t) idx (modal : Model.ask_modal) :
    Model.ask_modal =
  let n = List.length modal.Model.ask.questions in
  if n <= 0 then modal
  else
    let question_idx = Text_util.clamp_index n idx in
    let cursor =
      match List.nth_opt modal.Model.ask.questions question_idx with
      | None -> 0
      | Some q -> (
          match ask_question_response m modal q with
          | Some (Wire_approvals.Ask_chose ids) ->
              let is_chosen (ch : Wire_approvals.ask_choice) =
                List.exists (String.equal ch.choice_id) ids
              in
              Option.value ~default:0 (List.find_index is_chosen q.choices)
          | Some (Wire_approvals.Ask_wrote _) -> List.length q.choices
          | Some Wire_approvals.Ask_skipped ->
              List.length q.choices + if q.allow_free_text then 1 else 0
          | None -> 0)
    in
    {
      modal with
      question_idx;
      cursor;
      Model.prompt_scroll = 0;
      Model.editing_free_text = false;
    }

let ask_modal_step_question ~delta (m : Model.t) (modal : Model.ask_modal) :
    Model.ask_modal =
  let n = List.length modal.Model.ask.questions in
  if n <= 1 then modal
  else
    let raw = (modal.Model.question_idx + delta) mod n in
    let idx = if raw < 0 then raw + n else raw in
    ask_modal_select_question m idx modal

let ask_modal_set_editing_free_text editing (modal : Model.ask_modal) : Model.ask_modal =
  if not editing then { modal with Model.editing_free_text = false }
  else
    match ask_modal_current_question modal with
    | Some q when q.allow_free_text ->
        let free_idx = List.length q.choices in
        { modal with Model.cursor = free_idx; editing_free_text = true }
    | Some _ | None -> { modal with Model.editing_free_text = false }

let ask_modal_enter_free_text (modal : Model.ask_modal) : Model.ask_modal =
  ask_modal_set_editing_free_text true modal

let ask_modal_toggle_or_select_choice choice_idx (m : Model.t)
    (modal : Model.ask_modal) : Model.t =
  let pressed =
    Option.bind (ask_modal_current_question modal)
      (fun (q : Wire_approvals.ask_question) -> List.nth_opt q.choices choice_idx)
  in
  match pressed with
  | None -> m
  | Some pressed ->
      with_current_ask_draft
        (fun (q : Wire_approvals.ask_question) d ->
          let picked =
            match q.mode with
            | Wire_approvals.Ask_single -> [ pressed.choice_id ]
            | Wire_approvals.Ask_multi ->
                (* From what is marked: a choice that a text or a skip replaced
                   is not part of the answer any more. *)
                let marked =
                  match answer_of_draft d with
                  | Some (Wire_approvals.Ask_chose ids) -> ids
                  | Some (Wire_approvals.Ask_wrote _ | Wire_approvals.Ask_skipped)
                  | None ->
                      []
                in
                List.filter_map
                  (fun (c : Wire_approvals.ask_choice) ->
                    let was_marked = List.exists (String.equal c.choice_id) marked in
                    let is_marked =
                      if String.equal c.choice_id pressed.choice_id then
                        not was_marked
                      else was_marked
                    in
                    if is_marked then Some c.choice_id else None)
                  q.choices
          in
          let mode =
            if picked = [] && has_text d then Model.Ask_mode_free_text
            else Model.Ask_mode_choices picked
          in
          { d with Model.mode; skipped = false })
        m
        { modal with Model.cursor = choice_idx; editing_free_text = false }

let ask_modal_toggle_skip (m : Model.t) (modal : Model.ask_modal) : Model.t =
  with_current_ask_draft
    (fun _q d -> { d with Model.skipped = not d.Model.skipped })
    m
    { modal with Model.editing_free_text = false }

let ask_modal_set_skipped (m : Model.t) (modal : Model.ask_modal) : Model.t =
  with_current_ask_draft
    (fun _q d -> { d with Model.skipped = true })
    m
    { modal with Model.editing_free_text = false }

let answer_with_text (d : Model.ask_question_draft) =
  { d with Model.mode = Model.Ask_mode_free_text; skipped = false }

let ask_modal_edit_free_text (edit : Masc_tui_term.Text_cursor.edit) (m : Model.t)
    (modal : Model.ask_modal) : Model.t =
  if not modal.Model.editing_free_text then m
  else
    let edit : Masc_tui_term.Text_cursor.edit =
      match edit with
      | Insert raw ->
          Insert
            (raw
            |> String.map (function '\n' | '\r' | '\t' -> ' ' | c -> c)
            |> Masc_tui_term.Grapheme.sanitize_controls)
      | Backspace | Delete | Kill_word | Kill_line_start | Move _ -> edit
    in
    with_current_ask_draft
      (fun _q d ->
        let free_text, free_text_cursor =
          Masc_tui_term.Text_cursor.apply edit ~text:d.Model.free_text ~cursor:d.Model.free_text_cursor
        in
        let edited = { d with Model.free_text; free_text_cursor } in
        if String.equal free_text d.Model.free_text || not (has_text edited) then
          edited
        else answer_with_text edited)
      m modal

let ask_modal_confirm_free_text (m : Model.t) (modal : Model.ask_modal) :
    Model.t * bool =
  let modal = { modal with Model.editing_free_text = false } in
  let is_written =
    match ask_modal_current_question modal with
    | Some q -> has_text (ask_question_draft_for m modal q)
    | None -> false
  in
  if is_written then
    (with_current_ask_draft (fun _q d -> answer_with_text d) m modal, true)
  else ({ m with Model.ask_modal = Some modal }, false)

let ask_modal_open ?preselect_choice_1based (m : Model.t)
    (modal : Model.ask_modal) : Model.t =
  let modal = ask_modal_select_question m 0 modal in
  let shown = { m with Model.ask_modal = Some modal } in
  match preselect_choice_1based, modal.Model.ask.questions with
  | Some n, q :: _ when n >= 1 -> (
      match List.nth_opt q.choices (n - 1) with
      | None -> shown
      | Some ch ->
          let is_marked =
            match ask_question_response m modal q with
            | Some (Wire_approvals.Ask_chose ids) ->
                List.exists (String.equal ch.choice_id) ids
            | Some (Wire_approvals.Ask_wrote _ | Wire_approvals.Ask_skipped)
            | None ->
                false
          in
          if is_marked then
            { m with Model.ask_modal = Some (ask_modal_set_cursor (n - 1) modal) }
          else ask_modal_toggle_or_select_choice (n - 1) m modal)
  | Some _, _ | None, _ -> shown
