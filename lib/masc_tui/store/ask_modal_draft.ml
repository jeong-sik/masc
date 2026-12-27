open Masc_tui_core
open Masc_tui_protocol

let equal_ask_answer_mode a b =
  match a, b with
  | Model.Ask_mode_unanswered, Model.Ask_mode_unanswered
  | Model.Ask_mode_choices, Model.Ask_mode_choices
  | Model.Ask_mode_free_text, Model.Ask_mode_free_text
  | Model.Ask_mode_skipped, Model.Ask_mode_skipped ->
      true
  | Model.Ask_mode_unanswered, (Model.Ask_mode_choices | Model.Ask_mode_free_text | Model.Ask_mode_skipped)
  | Model.Ask_mode_choices, (Model.Ask_mode_unanswered | Model.Ask_mode_free_text | Model.Ask_mode_skipped)
  | Model.Ask_mode_free_text, (Model.Ask_mode_unanswered | Model.Ask_mode_choices | Model.Ask_mode_skipped)
  | Model.Ask_mode_skipped, (Model.Ask_mode_unanswered | Model.Ask_mode_choices | Model.Ask_mode_free_text) ->
      false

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
    Model.choice_ids = [];
    free_text = "";
    free_text_cursor = 0;
    mode = Model.Ask_mode_unanswered;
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

let ask_question_draft_for (modal : Model.ask_modal) (q : Wire_approvals.ask_question) :
    Model.ask_question_draft =
  match Model.Ask_draft_map.find_opt (modal.Model.ask.ask_id, q.question_id) modal.Model.per_question with
  | Some d -> d
  | None -> empty_ask_question_draft

let ask_question_response (modal : Model.ask_modal) (q : Wire_approvals.ask_question) :
    Wire_approvals.ask_response option =
  let d = ask_question_draft_for modal q in
  match d.Model.mode with
  | Model.Ask_mode_choices ->
      if d.Model.choice_ids = [] then None
      else Some (Wire_approvals.Ask_chose d.Model.choice_ids)
  | Model.Ask_mode_free_text ->
      let trimmed = String.trim d.Model.free_text in
      if String.equal trimmed "" then None
      else Some (Wire_approvals.Ask_wrote trimmed)
  | Model.Ask_mode_skipped -> Some Wire_approvals.Ask_skipped
  | Model.Ask_mode_unanswered -> None

let ask_modal_all_answered (modal : Model.ask_modal) =
  modal.Model.ask.questions <> []
  && List.for_all
       (fun q -> Option.is_some (ask_question_response modal q))
       modal.Model.ask.questions

let escape_discards_draft (modal : Model.ask_modal) =
  Option.is_some modal.lane_addon_declaration_id && not modal.editing_free_text
  && List.exists (fun question -> Option.is_some (ask_question_response modal question))
       modal.ask.questions

let ask_modal_build_answers (modal : Model.ask_modal) =
  let rec loop idx acc = function
    | [] ->
        if acc = [] then Error 0 else Ok (List.rev acc)
    | (q : Wire_approvals.ask_question) :: rest -> (
        match ask_question_response modal q with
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

let ask_modal_for ?preselect_choice_1based (ask : Wire_approvals.ask_row) : Model.ask_modal =
  let per_question, cursor =
    match preselect_choice_1based, ask.questions with
    | Some n, q :: _ when n >= 1 -> (
        match List.nth_opt q.choices (n - 1) with
        | Some ch ->
            let draft =
              {
                empty_ask_question_draft with
                Model.choice_ids = [ ch.choice_id ];
                mode = Model.Ask_mode_choices;
              }
            in
            ( Model.Ask_draft_map.singleton (ask.ask_id, q.question_id) draft
            , n - 1 )
        | None -> (Model.Ask_draft_map.empty, 0))
    | Some _, _ | None, _ -> (Model.Ask_draft_map.empty, 0)
  in
  {
    ask;
    Model.lane_addon_declaration_id = None;
    opens_study = false;
    Model.question_idx = 0;
    cursor;
    Model.prompt_scroll = 0;
    per_question;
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
    opens_study = Option.is_some row.study }

let with_current_ask_draft f (modal : Model.ask_modal) : Model.ask_modal =
  match ask_modal_current_question modal with
  | None -> modal
  | Some q ->
      let key = (modal.Model.ask.ask_id, q.question_id) in
      let prev = ask_question_draft_for modal q in
      let next = f q prev in
      {
        modal with
        Model.per_question = Model.Ask_draft_map.add key next modal.Model.per_question;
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

let ask_modal_prompt_markdown ~compact (ask : Wire_approvals.ask_row)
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

let ask_modal_select_question idx (modal : Model.ask_modal) : Model.ask_modal =
  let n = List.length modal.Model.ask.questions in
  if n <= 0 then modal
  else
    let question_idx = Text_util.clamp_index n idx in
    let cursor =
      match List.nth_opt modal.Model.ask.questions question_idx with
      | None -> 0
      | Some q -> (
          let d = ask_question_draft_for modal q in
          match d.Model.mode with
          | Model.Ask_mode_choices -> (
              match d.Model.choice_ids with
              | first_id :: _ ->
                  let rec find i = function
                    | [] -> 0
                    | (ch : Wire_approvals.ask_choice) :: rest ->
                        if String.equal ch.choice_id first_id then i
                        else find (i + 1) rest
                  in
                  find 0 q.choices
              | [] -> 0)
          | Model.Ask_mode_free_text when q.allow_free_text -> List.length q.choices
          | Model.Ask_mode_free_text -> 0
          | Model.Ask_mode_skipped ->
              List.length q.choices + if q.allow_free_text then 1 else 0
          | Model.Ask_mode_unanswered -> 0)
    in
    {
      modal with
      question_idx;
      cursor;
      Model.prompt_scroll = 0;
      Model.editing_free_text = false;
    }

let ask_modal_step_question ~delta (modal : Model.ask_modal) : Model.ask_modal =
  let n = List.length modal.Model.ask.questions in
  if n <= 1 then modal
  else
    let raw = (modal.Model.question_idx + delta) mod n in
    let idx = if raw < 0 then raw + n else raw in
    ask_modal_select_question idx modal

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

let ask_modal_toggle_or_select_choice choice_idx (modal : Model.ask_modal) : Model.ask_modal =
  match ask_modal_current_question modal with
  | None -> modal
  | Some q -> (
      match List.nth_opt q.choices choice_idx with
      | None -> modal
      | Some ch ->
          let modal1 =
            { modal with Model.cursor = choice_idx; editing_free_text = false }
          in
          with_current_ask_draft
            (fun (q : Wire_approvals.ask_question) d ->
              match q.mode with
              | Wire_approvals.Ask_single ->
                  {
                    d with
                    Model.choice_ids = [ ch.choice_id ];
                    mode = Model.Ask_mode_choices;
                  }
              | Wire_approvals.Ask_multi ->
                  let already =
                    List.exists (String.equal ch.choice_id) d.Model.choice_ids
                  in
                  let next_set =
                    if already then
                      List.filter
                        (fun id -> not (String.equal id ch.choice_id))
                        d.Model.choice_ids
                    else ch.choice_id :: d.Model.choice_ids
                  in
                  (* Keep canonical choice order from q.choices *)
                  let choice_ids =
                    List.filter_map
                      (fun (c : Wire_approvals.ask_choice) ->
                        if List.exists (String.equal c.choice_id) next_set then
                          Some c.choice_id
                        else None)
                      q.choices
                  in
                  let mode =
                    if choice_ids <> [] then Model.Ask_mode_choices
                    else if not (String.equal (String.trim d.Model.free_text) "") then
                      Model.Ask_mode_free_text
                    else Model.Ask_mode_unanswered
                  in
                  { d with Model.choice_ids; mode })
            modal1)

let ask_modal_toggle_skip (modal : Model.ask_modal) : Model.ask_modal =
  with_current_ask_draft
    (fun _q d ->
      if equal_ask_answer_mode d.Model.mode Model.Ask_mode_skipped then
        let mode =
          if d.Model.choice_ids <> [] then Model.Ask_mode_choices
          else if not (String.equal (String.trim d.Model.free_text) "") then
            Model.Ask_mode_free_text
          else Model.Ask_mode_unanswered
        in
        { d with Model.mode }
      else { d with Model.mode = Model.Ask_mode_skipped })
    { modal with Model.editing_free_text = false }

let ask_modal_set_skipped (modal : Model.ask_modal) : Model.ask_modal =
  with_current_ask_draft
    (fun _q d -> { d with Model.mode = Model.Ask_mode_skipped })
    { modal with Model.editing_free_text = false }

let ask_modal_edit_free_text (edit : Masc_tui_term.Text_cursor.edit) (modal : Model.ask_modal) : Model.ask_modal =
  if not modal.Model.editing_free_text then modal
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
        let mode =
          if String.equal free_text d.Model.free_text then d.Model.mode
          else if not (String.equal (String.trim free_text) "") then
            Model.Ask_mode_free_text
          else if d.Model.choice_ids <> [] then Model.Ask_mode_choices
          else Model.Ask_mode_unanswered
        in
        { d with Model.free_text; free_text_cursor; mode })
      modal

let ask_modal_confirm_free_text (modal : Model.ask_modal) : Model.ask_modal * bool =
  match ask_modal_current_question modal with
  | None -> ({ modal with Model.editing_free_text = false }, false)
  | Some q ->
      let d = ask_question_draft_for modal q in
      let trimmed = String.trim d.Model.free_text in
      let has_text = not (String.equal trimmed "") in
      let next_modal =
        with_current_ask_draft
          (fun _q d ->
            if has_text then
              { d with Model.mode = Model.Ask_mode_free_text }
            else
              let mode =
                if d.Model.choice_ids <> [] then Model.Ask_mode_choices
                else Model.Ask_mode_unanswered
              in
              { d with Model.mode })
          { modal with Model.editing_free_text = false }
      in
      (next_modal, has_text)
