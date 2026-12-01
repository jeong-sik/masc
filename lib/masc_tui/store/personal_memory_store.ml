open Masc_tui_core
open Masc_tui_protocol
module W = Wire_personal_memory

type listing =
  | Reading
  | Not_sent of Rbac.deny_reason
  | Failed of W.read_failure
  | Loaded of W.inventory

type confirmation = {
  fact : W.fact;
  reason_input : string;
}

type retraction =
  | Idle
  | Confirming of confirmation
  | Withdrawn
  | Sending of W.retraction_request
  | Answered of { memory_id : string; outcome : W.retraction_outcome }

type view = {
  keeper : string;
  generation : int;
  listing : listing;
  cursor : string option;
  retraction : retraction;
}

type t = {
  last_generation : int;
  current : view option;
  unanswered : string list;
}

let empty = { last_generation = 0; current = None; unanswered = [] }
let view t = t.current
let close t = { t with current = None }

let update f t = { t with current = Option.map f t.current }

(* The generation counts across views: a reply for a closed view must not
   match the one opened after it. *)
let opened ~keeper listing t =
  let generation = t.last_generation + 1 in
  { t with
    last_generation = generation
  ; current =
      Some { keeper; generation; listing; cursor = None; retraction = Idle }
  }

let open_reading ~keeper t =
  let t = opened ~keeper Reading t in
  (t, t.last_generation)

let open_not_sent ~keeper reason t = opened ~keeper (Not_sent reason) t

let read_again t =
  Option.map
    (fun (view : view) ->
      let generation = t.last_generation + 1 in
      let retraction =
        match view.retraction with
        | Confirming _ -> Withdrawn
        | (Idle | Withdrawn | Sending _ | Answered _) as kept -> kept
      in
      ( { t with
          last_generation = generation
        ; current =
            Some { view with generation; listing = Reading; retraction }
        }
      , view.keeper
      , generation ))
    t.current

let facts (view : view) =
  match view.listing with
  | Loaded (W.Snapshot { facts; revision = _ }) -> facts
  | Loaded W.No_snapshot | Reading | Not_sent _ | Failed _ -> []

let selection_index (view : view) =
  Option.bind view.cursor (fun chosen ->
    List.find_index
      (fun (fact : W.fact) -> String.equal fact.memory_id chosen)
      (facts view))

let selected (view : view) =
  Option.bind (selection_index view) (List.nth_opt (facts view))

let observe ~keeper ~generation result t =
  update
    (fun (view : view) ->
      match view.listing with
      | Reading
        when view.generation = generation && String.equal view.keeper keeper ->
          let listing =
            match result with
            | Ok inventory -> Loaded inventory
            | Error failure -> Failed failure
          in
          let view = { view with listing } in
          let cursor =
            match (view.cursor, facts view) with
            | None, (first : W.fact) :: _ -> Some first.memory_id
            | (Some _ as kept), _ -> kept
            | None, [] -> None
          in
          { view with cursor }
      | Reading | Not_sent _ | Failed _ | Loaded _ -> view)
    t

let move ~direction ~page_rows t =
  update
    (fun (view : view) ->
      match facts view with
      | [] -> view
      | rows ->
          let current = selection_index view and length = List.length rows in
          let relative delta =
            Option.value current ~default:(if delta < 0 then length else -1)
            + delta
          in
          let index =
            match direction with
            | Masc_tui_keymap.Keymap.Up -> relative (-1)
            | Down -> relative 1
            | Page_up -> relative (-page_rows)
            | Page_down -> relative page_rows
            | Home -> 0
            | End -> length - 1
            | Left | Right -> Option.value current ~default:0
          in
          let index = Store_scroll.clamp_index length index in
          let cursor =
            Option.map
              (fun (fact : W.fact) -> fact.memory_id)
              (List.nth_opt rows index)
          in
          { view with cursor })
    t

let has_unanswered t = t.unanswered <> []

(* The answer to a retraction reads the list again, which would drop a
   confirmation under the operator's typing, so none opens while one is out.
   A view opened after the sending one was closed waits the same way. *)
let begin_confirmation t =
  if has_unanswered t then t
  else
    update
      (fun (view : view) ->
        match view.retraction with
        | Confirming _ | Sending _ -> view
        | Idle | Withdrawn | Answered _ -> (
            match selected view with
            | Some fact ->
                { view with
                  retraction = Confirming { fact; reason_input = "" }
                }
            | None -> view))
      t

let on_confirmation f t =
  update
    (fun (view : view) ->
      match view.retraction with
      | Confirming confirmation -> { view with retraction = f confirmation }
      | Idle | Withdrawn | Sending _ | Answered _ -> view)
    t

let cancel_confirmation t = on_confirmation (fun _ -> Idle) t
let withdraw_confirmation t = on_confirmation (fun _ -> Withdrawn) t

let edit_reason edit t =
  on_confirmation
    (fun c -> Confirming { c with reason_input = edit c.reason_input })
    t

let append_reason text t = edit_reason (fun input -> input ^ text) t
let backspace_reason t = edit_reason Text_util.drop_last_utf8 t
let clear_reason t = edit_reason (fun _ -> "") t

let send ~plan_id t =
  match t.current with
  | None -> None
  | Some view -> (
      match view.retraction with
      | Idle | Withdrawn | Sending _ | Answered _ -> None
      | Confirming { fact; reason_input } ->
          Option.map
            (fun reason ->
              let request : W.retraction_request =
                { keeper = view.keeper
                ; plan_id
                ; memory_id = fact.memory_id
                ; reason
                }
              in
              ( { t with
                  current = Some { view with retraction = Sending request }
                ; unanswered = plan_id :: t.unanswered
                }
              , request ))
            (W.reason_of_input reason_input))

let answer (request : W.retraction_request) outcome t =
  let t =
    { t with
      unanswered =
        List.filter
          (fun sent -> not (String.equal sent request.plan_id))
          t.unanswered
    }
  in
  update
    (fun (view : view) ->
      match view.retraction with
      | Sending sent when String.equal sent.plan_id request.plan_id ->
          { view with
            retraction = Answered { memory_id = request.memory_id; outcome }
          }
      | Idle | Confirming _ | Withdrawn | Sending _ | Answered _ -> view)
    t

let rereads_after : W.retraction_outcome -> bool = function
  | W.Retracted _ | W.Not_current | W.Not_taken _ | W.Unconfirmed _ -> true
  | W.Rejected _ -> false

type read_back =
  | Still_listed
  | No_longer_listed
  | Not_read

let read_back ~memory_id (view : view) =
  match view.listing with
  | Reading | Not_sent _ | Failed _ -> Not_read
  | Loaded (W.No_snapshot | W.Snapshot _) ->
      if
        List.exists
          (fun (fact : W.fact) -> String.equal fact.memory_id memory_id)
          (facts view)
      then Still_listed
      else No_longer_listed

let holds_rows t =
  match t.current with
  | None -> false
  | Some view -> (
      match view.listing with
      | Loaded (W.No_snapshot | W.Snapshot _) -> true
      | Reading | Not_sent _ | Failed _ -> false)

let forget_unanswered t = { t with unanswered = [] }
