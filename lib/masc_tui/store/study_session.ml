open Masc_tui_core
open Masc_tui_protocol

type section = Round | Review
type read = Idle | Reading | Changed
type failure = Read_failed of Say.t | Access_changed of Say.t
type page = Dormant | Loading | No_answers | Grades of Wire_study.report | Failed of Say.t

module By_id = Map.Make (String)

(* References to the exact lessons marked remembered in this sheet. An
   item id can outlive its verdict, answer or evidence. *)
type practice = Wire_study.card By_id.t

type t = {
  request : Wire_study.request;
  read : read;
  page : page;
  section : section;
  item : string option;
  remembered : practice;
  revealed : bool;
  scroll : int;
}

let empty =
  { request = { generation = 0; query = Wire_study.Latest };
    read = Idle; page = Dormant; section = Round; item = None;
    remembered = By_id.empty; revealed = false; scroll = 0 }

let leave t = { empty with request = t.request; page = t.page }

let start query t =
  let request = { Wire_study.generation = t.request.generation + 1; query } in
  { t with request; read = Reading }, request

let open_sheet query t =
  start query { empty with request = t.request; page = Loading }

(* A burst of notices during a read calls for one follow-up. A failed
   snapshot must look up the same installation and answer again. *)
let refresh t =
  match t.read with
  | Reading | Changed -> { t with read = Changed }, None
  | Idle ->
      let query = match t.request.query, t.page with
        | Snapshot target, Failed _ ->
            Wire_study.Resolve { declaration_id = target.declaration_id; ask_id = target.ask_id }
        | Snapshot _, (Dormant | Loading | No_answers | Grades _)
        | (Latest | Resolve _), (Dormant | Loading | No_answers | Grades _ | Failed _) ->
            t.request.query
      in
      let next, request = start query t in
      next, Some request

type position = { index : int; count : int; card : Wire_study.card }

let completed t = By_id.cardinal t.remembered

let finished t =
  match t.section, t.page with
  | Review, Grades report -> report.review <> [] && completed t = List.length report.review
  | Round, Grades _ | (Round | Review), (Dormant | Loading | No_answers | Failed _) -> false

let cards t =
  match t.page with
  | Grades report ->
      (match t.section with
       | Round -> report.round
       | Review when By_id.is_empty t.remembered -> report.review
       | Review ->
           List.filter (fun (c : Wire_study.card) -> not (By_id.mem c.item_id t.remembered))
             report.review)
  | Dormant | Loading | No_answers | Failed _ -> []

let current t =
  let all = cards t in
  let index = match t.item with
    | None -> 0
    | Some id ->
        Option.value ~default:0
          (List.find_index (fun (card : Wire_study.card) -> String.equal card.item_id id) all)
  in
  Option.map (fun card -> { index; count = List.length all; card }) (List.nth_opt all index)

let select item t = { t with item; revealed = false; scroll = 0 }

let select_index index t =
  let card = List.nth_opt (cards t) index in
  select (Option.map (fun (c : Wire_study.card) -> c.item_id) card) t

let move delta t =
  match current t with
  | None -> t
  | Some { index; count; _ } ->
      match t.section with
      | Round ->
          let next = Int.max 0 (Int.min (count - 1) (index + delta)) in
          if next = index then t else select_index next t
      | Review ->
          (* Even a single remaining card turns face down for the next try. *)
          select_index (((index + delta) mod count + count) mod count) t

let toggle_section t =
  let section = match t.section with Round -> Review | Review -> Round in
  let next = { t with section } in
  let item = match current t with
    | None -> None
    | Some { card; _ } ->
        let same (other : Wire_study.card) =
          String.equal card.item_id other.item_id
          && Float.equal card.observed_at other.observed_at
          && Option.equal String.equal card.judgment_id other.judgment_id
          && card.verdict = other.verdict in
        if List.exists same (cards next) then Some card.item_id else None
  in
  select item next

let turn_over t =
  match t.section, current t with
  | Review, Some _ -> { t with revealed = not t.revealed; scroll = 0 }
  | Round, (Some _ | None) | Review, None -> t

let confirm t =
  match t.section, current t with
  | Review, Some { index; card; _ } when t.revealed ->
      let remembered = By_id.add card.item_id card t.remembered in
      (* The next card takes the removed card's place. Past the last one,
         [None] starts at the first remaining card. *)
      select_index index { t with remembered }
  | Review, None when finished t -> select None { t with remembered = By_id.empty }
  | (Round | Review), (Some _ | None) -> t

let scroll_by ~max_scroll delta t =
  { t with scroll = Int.max 0 (Int.min max_scroll (Int.min t.scroll max_scroll + delta)) }

let selection t =
  match current t with Some p -> Some p.card.item_id | None -> t.item

(* A transient hold or its new deadline cannot change the graded lesson
   under the reader. A new verdict, explanation or citation still can. *)
let lesson (card : Wire_study.card) =
  match card.grading_problem with
  | Some (Grade_wait (Some _)) -> { card with grading_problem = Some (Grade_wait None) }
  | Some (Grade_wait None | Grade_failed _ | Grants_changed | Body_unavailable | Exceeds_frame)
  | None -> card

let show (report : Wire_study.report) t =
  let previous = current t in
  let item = match previous with Some p -> Some p.card.item_id | None -> t.item in
  let keep acc (card : Wire_study.card) =
    match By_id.find_opt card.item_id t.remembered with
    | Some prior when lesson prior = lesson card -> By_id.add card.item_id card acc
    | None | Some _ -> acc
  in
  let remembered =
    if By_id.is_empty t.remembered then By_id.empty
    else List.fold_left keep By_id.empty report.review
  in
  let fresh = { t with page = Grades report; item; remembered } in
  (* Follow a reordering. A revised lesson needs a fresh reveal, even
     when the same question remains selected. *)
  match previous, current fresh with
  | Some before, Some after when lesson before.card = lesson after.card -> fresh
  | (Some _ | None), Some after -> select (Some after.card.item_id) fresh
  | (Some _ | None), None -> select None fresh

let receive ~generation result t =
  if generation <> t.request.generation then t, None
  else match t.read with
    | Idle -> t, None
    | (Reading | Changed) as read ->
        let t = { t with read = Idle } in
        let finish next =
          match read with
          | Changed -> refresh next
          | Reading | Idle -> next, None
        in
        let failed reason = { t with item = selection t; page = Failed reason } in
        (match result with
         | Error (Access_changed reason) -> leave (failed reason), None
         | Error (Read_failed reason) ->
             (* If the visible worker retired, look it up once. A failure
                during recovery or initial loading only follows a new notice. *)
             (match t.page with
              | Grades _ -> refresh (failed reason)
              | Dormant | Loading | No_answers | Failed _ -> finish (failed reason))
         | Ok (Wire_study.Latest_answer (Some target)) ->
             let t, request = start (Wire_study.Snapshot target) { t with page = Loading } in
             { t with read }, Some request
         | Ok (Wire_study.Recorded_awaiting_worker { declaration_id; ask_id }) ->
             (* F9 chose this answer. The next notice must not move the
                operator to a different quiz whose worker woke up first. *)
             let query = Wire_study.Resolve { declaration_id; ask_id } in
             finish { t with request = { t.request with query }; page = Loading }
         | Ok (Latest_answer None) ->
             let page = match t.request.query with
               | Resolve _ -> Loading
               | Latest | Snapshot _ -> No_answers
             in
             finish { t with page }
         | Ok (Wire_study.Results report) -> finish (show report t))
