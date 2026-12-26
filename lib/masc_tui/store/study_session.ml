open Masc_tui_core
open Masc_tui_protocol

type section = Round | Review
type read = Idle | Reading | Changed
type failure = Read_failed of Say.t | Access_changed of Say.t
type page = Dormant | Loading | No_answers | Grades of Wire_study.report | Failed of Say.t
type t = {
  request : Wire_study.request;
  read : read;
  page : page;
  section : section;
  item : string option;
  revealed : bool;
  scroll : int;
}

let empty =
  { request = { generation = 0; query = Wire_study.Latest };
    read = Idle; page = Dormant; section = Round; item = None; revealed = false; scroll = 0 }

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

let cards t =
  match t.page with
  | Grades report -> (match t.section with Round -> report.round | Review -> report.review)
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

let move delta t =
  match current t with
  | None -> t
  | Some { index; count; _ } ->
      let next = Int.max 0 (Int.min (count - 1) (index + delta)) in
      if next = index then t
      else select (Option.map (fun (c : Wire_study.card) -> c.item_id)
                     (List.nth_opt (cards t) next)) t

let toggle_section t =
  let section = match t.section with Round -> Review | Review -> Round in
  select None { t with section }

let turn_over t =
  match t.section, current t with
  | Review, Some _ -> { t with revealed = not t.revealed; scroll = 0 }
  | Round, (Some _ | None) | Review, None -> t

let scroll_by ~max_scroll delta t =
  { t with scroll = Int.max 0 (Int.min max_scroll (Int.min t.scroll max_scroll + delta)) }

let selection t =
  match current t with Some p -> Some p.card.item_id | None -> t.item

let show report t =
  let item = selection t in
  let fresh = { t with page = Grades report; item } in
  (* A new grade may remove the card on screen. Never show the answer of a
     replacement card just because its predecessor was turned over. *)
  match item, current fresh with
  | Some before, Some after when String.equal before after.card.item_id ->
      fresh
  | (Some _ | None), (Some _ | None) -> select None fresh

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
         | Error (Access_changed reason) -> failed reason, None
         | Error (Read_failed reason) ->
             (* If the visible worker retired, look it up once. A failure
                during recovery or initial loading only follows a new notice. *)
             (match t.page with
              | Grades _ -> refresh (failed reason)
              | Dormant | Loading | No_answers | Failed _ -> finish (failed reason))
         | Ok (Wire_study.Latest_answer (Some target)) ->
             let t, request = start (Wire_study.Snapshot target) { t with page = Loading } in
             { t with read }, Some request
         | Ok (Wire_study.Latest_answer None) ->
             let page = match t.request.query with
               | Resolve _ -> Loading
               | Latest | Snapshot _ -> No_answers
             in
             finish { t with page }
         | Ok (Wire_study.Results report) -> finish (show report t))
