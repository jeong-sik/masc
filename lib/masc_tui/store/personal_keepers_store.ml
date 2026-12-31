open Masc_tui_core
open Masc_tui_protocol

type ephemeral_turn = {
  keeper_id : string;
  message : string;
  answer : Wire_personal_keepers.turn_answer;
}

type conversation_listing = {
  listed_keeper_id : string;
  current_id : string option;
  summaries : Wire_personal_keepers.conversation_summary list;
}

type t = {
  keepers : Wire_personal_keepers.personal_keeper list Observed.t;
  own_keeper_forbidden : string option;
  selected_keeper_idx : int;
  selected_keeper_id : string option;
  conversation : (string * Wire_personal_keepers.conversation_snapshot) Observed.t;
  conversation_listing : conversation_listing option;
  requested_conversation_id : string option;
  selected_conv_idx : int;
  conversation_forbidden : string option;
  ephemeral_turns : ephemeral_turn list;
  turn_in_flight : (string * string) option;
  last_turn_error : (string * string) option;
  turn_retry_drafts : (string * string) list;
  delete_armed_conv_id : string option;
  delete_in_flight : string option;
  last_delete_notice : string option;
  transcript_scroll : int;
}

let empty =
  {
    keepers = Observed.unreported;
    own_keeper_forbidden = None;
    selected_keeper_idx = 0;
    selected_keeper_id = None;
    conversation = Observed.unreported;
    conversation_listing = None;
    requested_conversation_id = None;
    selected_conv_idx = 0;
    conversation_forbidden = None;
    ephemeral_turns = [];
    turn_in_flight = None;
    last_turn_error = None;
    turn_retry_drafts = [];
    delete_armed_conv_id = None;
    delete_in_flight = None;
    last_delete_notice = None;
    transcript_scroll = 0;
  }

let purge _t = empty

let mark_stale t =
  {
    t with
    keepers = Observed.invalidate t.keepers;
    conversation = Observed.invalidate t.conversation;
  }

let clamp_idx count idx =
  if count <= 0 then 0 else Int.max 0 (Int.min (count - 1) idx)

let keepers_list t =
  match Observed.to_option t.keepers with
  | Some rows -> rows
  | None -> []

let selected_keeper t =
  let rows = keepers_list t in
  match rows with
  | [] -> None
  | _ -> (
      match t.selected_keeper_id with
      | Some kid -> (
          match
            List.find_opt
              (fun (k : Wire_personal_keepers.personal_keeper) ->
                String.equal k.keeper_id kid)
              rows
          with
          | Some k -> Some k
          | None -> List.nth_opt rows (clamp_idx (List.length rows) t.selected_keeper_idx))
      | None ->
          List.nth_opt rows (clamp_idx (List.length rows) t.selected_keeper_idx))

let selected_keeper_id t =
  match selected_keeper t with
  | Some k -> Some k.keeper_id
  | None -> t.selected_keeper_id

let conversation_for_selected t =
  match (selected_keeper_id t, Observed.to_option t.conversation) with
  | Some kid, Some (ckid, snap) when String.equal kid ckid -> Some snap
  | Some _, Some _ | Some _, None | None, _ -> None

let listing_for_selected t =
  match (selected_keeper_id t, t.conversation_listing) with
  | Some kid, Some listing when String.equal kid listing.listed_keeper_id ->
      Some listing
  | Some _, Some _ | Some _, None | None, _ -> None

type turn_target = Refresh_current | Compose_with of string option

let turn_target_for_selected t =
  match selected_keeper_id t, t.conversation with
  | Some selected, Observed.Value { data = (keeper, snapshot); freshness = Observed.Fresh; _ } ->
      if not (String.equal selected keeper) then Refresh_current
      else
        (match snapshot.current_conversation_id with
         | None -> Compose_with None
         | Some _ as current when Option.equal String.equal current snapshot.conversation_id ->
             Compose_with current
         | Some _ -> Refresh_current)
  | None, Observed.Value _
  | Some _, Observed.Value { freshness = Observed.Stale; _ }
  | _, (Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _) ->
      Refresh_current

let turn_retry_draft ~keeper_id t = List.assoc_opt keeper_id t.turn_retry_drafts

let selected_conversation_summary t =
  match listing_for_selected t with
  | None -> None
  | Some { summaries; _ } ->
      let n = List.length summaries in
      if n <= 0 then None
      else List.nth_opt summaries (clamp_idx n t.selected_conv_idx)

let delete_target_conversation_id t =
  match selected_conversation_summary t with
  | Some c -> Some c.conversation_id
  | None -> (
      match conversation_for_selected t with
      | Some snap -> (
          match snap.conversation_id with
          | Some _ as id -> id
          | None -> snap.current_conversation_id)
      | None -> None)

let fallback_history_conversation_id t =
  match conversation_for_selected t with
  | None -> None
  | Some snap -> (
      match (snap.conversation_id, snap.current_conversation_id) with
      | None, None -> (
          let is_readable (c : Wire_personal_keepers.conversation_summary) =
            match c.deletion with
            | Wire_personal_keepers.Deletion_kept -> true
            | Wire_personal_keepers.Deletion_failed -> false
          in
          match selected_conversation_summary t with
          | Some c when is_readable c -> Some c.conversation_id
          | Some _ | None ->
              Option.map
                (fun (c : Wire_personal_keepers.conversation_summary) ->
                  c.conversation_id)
                (List.find_opt is_readable snap.conversations))
      | Some _, _ | None, Some _ -> None)

let ephemeral_turns_for ~keeper_id t =
  List.filter
    (fun (e : ephemeral_turn) -> String.equal e.keeper_id keeper_id)
    t.ephemeral_turns

let index_of_keeper_id kid rows =
  let rec loop i = function
    | [] -> None
    | (k : Wire_personal_keepers.personal_keeper) :: rest ->
        if String.equal k.keeper_id kid then Some i else loop (i + 1) rest
  in
  loop 0 rows

let index_of_conv_id cid (rows : Wire_personal_keepers.conversation_summary list) =
  let rec loop i = function
    | [] -> None
    | (c : Wire_personal_keepers.conversation_summary) :: rest ->
        if String.equal c.conversation_id cid then Some i else loop (i + 1) rest
  in
  loop 0 rows

let apply_keepers ~observed_at (rows : Wire_personal_keepers.personal_keeper list) t =
  let count = List.length rows in
  let next_idx, next_id =
    if count = 0 then (0, None)
    else
      match Option.bind t.selected_keeper_id (fun kid -> index_of_keeper_id kid rows) with
      | Some idx -> (idx, t.selected_keeper_id)
      | None ->
          let idx = clamp_idx count t.selected_keeper_idx in
          let kid =
            Option.map
              (fun (k : Wire_personal_keepers.personal_keeper) -> k.keeper_id)
              (List.nth_opt rows idx)
          in
          (idx, kid)
  in
  let keeper_changed =
    not (Option.equal String.equal t.selected_keeper_id next_id)
  in
  {
    t with
    keepers = Observed.settle (Observed.answer ~observed_at rows) t.keepers;
    own_keeper_forbidden = None;
    selected_keeper_idx = next_idx;
    selected_keeper_id = next_id;
    conversation =
      if keeper_changed then Observed.unreported else t.conversation;
    conversation_listing =
      if keeper_changed then None else t.conversation_listing;
    requested_conversation_id =
      if keeper_changed then None else t.requested_conversation_id;
    conversation_forbidden =
      if keeper_changed then None else t.conversation_forbidden;
    delete_armed_conv_id =
      if keeper_changed then None else t.delete_armed_conv_id;
    transcript_scroll = if keeper_changed then 0 else t.transcript_scroll;
  }

let apply_conversation ~observed_at ~keeper_id
    (snap : Wire_personal_keepers.conversation_snapshot) t =
  let n = List.length snap.conversations in
  let target_cid =
    match snap.conversation_id with
    | Some _ as id -> id
    | None -> snap.current_conversation_id
  in
  let next_conv_idx =
    match Option.bind target_cid (fun cid -> index_of_conv_id cid snap.conversations) with
    | Some idx -> idx
    | None -> clamp_idx n t.selected_conv_idx
  in
  {
    t with
    conversation =
      Observed.settle (Observed.answer ~observed_at (keeper_id, snap)) t.conversation;
    conversation_listing =
      Some
        {
          listed_keeper_id = keeper_id;
          current_id = snap.current_conversation_id;
          summaries = snap.conversations;
        };
    conversation_forbidden = None;
    selected_conv_idx = next_conv_idx;
    delete_armed_conv_id =
      (match t.delete_armed_conv_id with
      | Some cid
        when List.exists
               (fun (c : Wire_personal_keepers.conversation_summary) ->
                 String.equal c.conversation_id cid)
               snap.conversations ->
          Some cid
      | Some _ | None -> None);
  }

let reserve_conversation ~keeper_id ~conversation_id ~read t =
  let matches_selection =
    Option.equal String.equal (selected_keeper_id t) (Some keeper_id)
    && Option.equal String.equal t.requested_conversation_id conversation_id
  in
  if not matches_selection then t
  else
    let base =
      match Observed.to_option t.conversation with
      | Some (ckid, _) when not (String.equal ckid keeper_id) ->
          Observed.unreported
      | Some _ | None -> t.conversation
    in
    { t with conversation = Observed.reserve read base }

let mark_own_keeper_forbidden ~at ~reason t =
  {
    t with
    keepers = Observed.failed ~reason ~retryable:false ~at;
    conversation = Observed.failed ~reason ~retryable:false ~at;
    conversation_listing = None;
    own_keeper_forbidden = Some reason;
    delete_armed_conv_id = None;
    delete_in_flight = None;
    turn_in_flight = None;
  }

let mark_conversation_forbidden ~at ~reason t =
  {
    t with
    conversation = Observed.failed ~reason ~retryable:false ~at;
    conversation_listing = None;
    conversation_forbidden = Some reason;
    delete_armed_conv_id = None;
  }

let clear_forbidden t =
  {
    t with
    own_keeper_forbidden = None;
    conversation_forbidden = None;
  }

let select_keeper_by_id kid t =
  let rows = keepers_list t in
  let next_idx =
    Option.value ~default:t.selected_keeper_idx (index_of_keeper_id kid rows)
  in
  let changed = not (Option.equal String.equal t.selected_keeper_id (Some kid)) in
  {
    t with
    selected_keeper_idx = next_idx;
    selected_keeper_id = Some kid;
    conversation = if changed then Observed.unreported else t.conversation;
    conversation_listing = if changed then None else t.conversation_listing;
    requested_conversation_id =
      if changed then None else t.requested_conversation_id;
    selected_conv_idx = if changed then 0 else t.selected_conv_idx;
    conversation_forbidden = if changed then None else t.conversation_forbidden;
    delete_armed_conv_id = if changed then None else t.delete_armed_conv_id;
    last_delete_notice = if changed then None else t.last_delete_notice;
    transcript_scroll = if changed then 0 else t.transcript_scroll;
  }

let move_keeper_selection ~delta t =
  let rows = keepers_list t in
  let count = List.length rows in
  if count <= 0 then
    { t with selected_keeper_idx = 0; selected_keeper_id = None }
  else
    let next_idx = clamp_idx count (t.selected_keeper_idx + delta) in
    match List.nth_opt rows next_idx with
    | Some k -> select_keeper_by_id k.keeper_id t
    | None -> t

type conv_fetch_target =
  | Fetch_none
  | Fetch_current
  | Fetch_conversation of string

let select_conversation_by_delta ~delta t =
  match listing_for_selected t with
  | None -> (t, Fetch_none)
  | Some { summaries; current_id; _ } ->
      let count = List.length summaries in
      if count <= 0 then ({ t with selected_conv_idx = 0 }, Fetch_none)
      else
        let next_idx = clamp_idx count (t.selected_conv_idx + delta) in
        let chosen = List.nth_opt summaries next_idx in
        let next_req, fetch_target =
          match chosen with
          | None -> (t.requested_conversation_id, Fetch_none)
          | Some c -> (
              match c.deletion with
              | Wire_personal_keepers.Deletion_failed ->
                  (* Never fetch ?conversation_id=<failed_id> (server returns 404). *)
                  (None, Fetch_none)
              | Wire_personal_keepers.Deletion_kept ->
                  let is_current =
                    Option.equal String.equal current_id
                      (Some c.conversation_id)
                  in
                  if is_current then (None, Fetch_current)
                  else (Some c.conversation_id, Fetch_conversation c.conversation_id))
        in
        ( {
            t with
            selected_conv_idx = next_idx;
            requested_conversation_id = next_req;
            delete_armed_conv_id = None;
            transcript_scroll = 0;
          }
        , fetch_target )

let set_requested_conversation cid t =
  { t with requested_conversation_id = cid; transcript_scroll = 0 }

let you_prefix = Say.make ~ko:"나: " ~en:"You: "

let wrap_transcript_text ~width ~prefix ~cont_prefix text =
  let module G = Masc_tui_term.Grapheme in
  let clean = Chat_secrets.scrub_secrets_in_text text in
  let max_w = Int.max 12 width in
  let prefix = G.sanitize_controls prefix in
  let cont_prefix = G.sanitize_controls cont_prefix in
  let first_avail = Int.max 8 (max_w - G.display_width prefix) in
  let cont_avail = Int.max 8 (max_w - G.display_width cont_prefix) in
  let sanitize_line raw =
    String.map (function '\r' | '\t' -> ' ' | c -> c) raw
    |> G.sanitize_controls
  in
  let wrap_first_line sanitized =
    if G.display_width sanitized <= first_avail then [ prefix ^ sanitized ]
    else
      let used_w = ref 0 in
      let cut = ref 0 in
      let stopped = ref false in
      G.iter_sanitized_clusters sanitized
        (fun ~start_offset:_ ~end_offset ~cell_width ->
          if not !stopped then
            if !cut > 0 && !used_w + cell_width > first_avail then
              stopped := true
            else begin
              used_w := !used_w + cell_width;
              cut := end_offset
            end);
      let len = String.length sanitized in
      let head = String.sub sanitized 0 !cut in
      if !cut >= len then [ prefix ^ head ]
      else
        let rest = String.sub sanitized !cut (len - !cut) in
        (prefix ^ head)
        :: List.map (fun s -> cont_prefix ^ s) (G.wrap_line ~width:cont_avail rest)
  in
  let wrap_cont_line sanitized =
    List.map (fun s -> cont_prefix ^ s) (G.wrap_line ~width:cont_avail sanitized)
  in
  let lines = String.split_on_char '\n' clean in
  let acc, _ =
    List.fold_left
      (fun (acc, is_first) raw ->
        let sanitized = sanitize_line raw in
        let wrapped =
          if is_first then wrap_first_line sanitized
          else wrap_cont_line sanitized
        in
        (List.rev_append wrapped acc, false))
      ([], true) lines
  in
  List.rev acc

let keeper_list_window ~total ~avail ~selected =
  if total <= 0 || avail <= 0 then (0, 0)
  else
    let budget =
      if total <= avail then total
      else if avail >= 5 then Int.max 4 (avail - 3)
      else avail
    in
    let start, _ =
      Masc_tui_ui.Table.compute_viewport ~total_rows:total
        ~viewport_rows:(Int.max 1 budget) ~scroll:0 ~selected:(Some selected)
    in
    (start, Int.min budget (Int.max 0 (total - start)))

let max_transcript_scroll ~lang ~pane_w ~pane_h t =
  let you_prefix = Say.resolve lang you_prefix in
  let you_cont =
    String.make (Masc_tui_term.Grapheme.display_width you_prefix) ' '
  in
  let inner_w = Int.max 0 (pane_w - 2) in
  let pad_x = if inner_w >= 40 then 1 else 0 in
  let cw = Int.max 12 (inner_w - (2 * pad_x)) in
  let inner_h = Int.max 0 (pane_h - 2) in
  let footer_h = if inner_h >= 6 then 1 else 0 in
  let snap_opt = conversation_for_selected t in
  let ephemeral =
    match selected_keeper_id t with
    | Some keeper_id -> ephemeral_turns_for ~keeper_id t
    | None -> []
  in
  let conv_rows =
    match listing_for_selected t with
    | Some { summaries; _ } -> Int.min 4 (List.length summaries)
    | None -> 0
  in
  let banner_rows =
    let count_opt = function Some _ -> 1 | None -> 0 in
    let matches_sel = function
      | Some (tk, _) ->
          Option.equal String.equal (selected_keeper_id t) (Some tk)
      | None -> false
    in
    count_opt t.delete_armed_conv_id
    + count_opt t.delete_in_flight
    + count_opt t.last_delete_notice
    + count_opt t.conversation_forbidden
    + (if matches_sel t.turn_in_flight then 1 else 0)
    + if matches_sel t.last_turn_error then 1 else 0
  in
  (* Header line (Keeper/Runtime) + banners + conv list & Turns hairline (or
     status row when no snapshot is loaded for this Keeper). *)
  let used_top =
    match snap_opt with
    | Some _ -> 1 + conv_rows + 1 + banner_rows
    | None ->
        let status_rows =
          match t.conversation with
          | Observed.Loading _ | Observed.Failed _ -> 1
          | Observed.Value _ | Observed.Absent | Observed.Unreported -> 0
        in
        1 + conv_rows + banner_rows + status_rows
  in
  let avail = Int.max 1 (inner_h - footer_h - used_top) in
  let total_lines =
    let snap_lines =
      match snap_opt with
      | None -> 0
      | Some s ->
          if s.turns = [] && ephemeral = [] then 1
          else
            List.fold_left
              (fun acc (turn : Wire_personal_keepers.conversation_turn) ->
                let user_lines =
                  List.length
                    (wrap_transcript_text ~width:cw ~prefix:you_prefix
                       ~cont_prefix:you_cont turn.message)
                in
                let reply_lines =
                  match turn.outcome with
                  | Wire_personal_keepers.Turn_answered { text; model; _ } ->
                      List.length
                        (wrap_transcript_text ~width:cw
                           ~prefix:(Printf.sprintf "Keeper (%s): " model)
                           ~cont_prefix:"  " text)
                  | Wire_personal_keepers.Turn_failed _
                  | Wire_personal_keepers.Turn_unrecorded _ ->
                      1
                in
                acc + user_lines + reply_lines + 1)
              0 s.turns
    in
    let eph_lines =
      List.fold_left
        (fun acc (ep : ephemeral_turn) ->
          let user_lines =
            List.length
              (wrap_transcript_text ~width:cw ~prefix:you_prefix
                 ~cont_prefix:you_cont ep.message)
          in
          let ans_lines =
            List.length
              (wrap_transcript_text ~width:cw ~prefix:"  " ~cont_prefix:"  "
                 ep.answer.text)
          in
          acc + user_lines + 1 + ans_lines + 1)
        0 ephemeral
    in
    snap_lines + eph_lines
  in
  Int.max 0 (total_lines - avail)

let scroll_transcript ?max_scroll ~delta t =
  let base =
    match max_scroll with
    | Some ms -> Int.min (Int.max 0 ms) t.transcript_scroll
    | None -> t.transcript_scroll
  in
  let next = Int.max 0 (base + delta) in
  let clamped =
    match max_scroll with
    | Some ms -> Int.min (Int.max 0 ms) next
    | None -> next
  in
  { t with transcript_scroll = clamped }

let start_turn_in_flight ~keeper_id ~preview t =
  {
    t with
    turn_in_flight = Some (keeper_id, preview);
    last_turn_error = None;
    delete_armed_conv_id = None;
  }

let clear_turn_in_flight_for ~keeper_id current =
  match current with
  | Some (tk, _) when not (String.equal tk keeper_id) -> current
  | Some _ | None -> None

let finish_turn_ok ~keeper_id ~message (answer : Wire_personal_keepers.turn_answer) t =
  let ephemeral_turns =
    match answer.recording with
    | Wire_personal_keepers.Turn_recorded _ -> t.ephemeral_turns
    | Wire_personal_keepers.Turn_ephemeral ->
        t.ephemeral_turns @ [ { keeper_id; message; answer } ]
  in
  let requested_conversation_id =
    match answer.recording with
    | Wire_personal_keepers.Turn_recorded _
      when Option.equal String.equal (selected_keeper_id t) (Some keeper_id) ->
        None
    | Wire_personal_keepers.Turn_recorded _
    | Wire_personal_keepers.Turn_ephemeral ->
        t.requested_conversation_id
  in
  {
    t with
    turn_in_flight = clear_turn_in_flight_for ~keeper_id t.turn_in_flight;
    last_turn_error = None;
    ephemeral_turns;
    requested_conversation_id;
    turn_retry_drafts = List.remove_assoc keeper_id t.turn_retry_drafts;
  }

let finish_turn_error ~keeper_id ~reason t =
  {
    t with
    turn_in_flight = clear_turn_in_flight_for ~keeper_id t.turn_in_flight;
    last_turn_error = Some (keeper_id, reason);
  }

let finish_turn_conflict ~keeper_id ~message ~reason t =
  let t = finish_turn_error ~keeper_id ~reason t in
  let conversation =
    match Observed.to_option t.conversation with
    | Some (keeper, _) when String.equal keeper keeper_id ->
        Observed.invalidate t.conversation
    | Some _ | None -> t.conversation
  in
  { t with conversation; turn_retry_drafts =
      (keeper_id, message) :: List.remove_assoc keeper_id t.turn_retry_drafts }

let arm_delete ~conversation_id t =
  { t with delete_armed_conv_id = Some conversation_id }

let disarm_delete t = { t with delete_armed_conv_id = None }

let detach_epoch_mutations t =
  let t =
    match t.delete_in_flight, t.requested_conversation_id with
    | Some deleting, Some requested when String.equal deleting requested ->
        set_requested_conversation None t
    | _ -> t
  in
  { t with
    turn_in_flight = None;
    delete_armed_conv_id = None;
    delete_in_flight = None;
    conversation = Observed.invalidate t.conversation;
  }

let start_delete_in_flight ~conversation_id t =
  {
    t with
    delete_armed_conv_id = None;
    delete_in_flight = Some conversation_id;
  }

let finish_delete_in_flight t = { t with delete_in_flight = None }

let set_delete_notice notice t = { t with last_delete_notice = notice }
