open Masc_tui_core
open Masc_tui_protocol
open Wire_models

type about = Order of string | Step of Models_edit.at | Account of string

type since =
  | Asked_for
  | Connected of {
      suggested : Wire_model_connections.suggestion option;
      places : Wire_models_answer.places;
      put : Models_save.put;
      saved_as : string;
    }
  | Got_into

type line = { spec : spec; outcome : Wire_model_check.outcome option }
type progress = Asking | Over | Broken of { why : Say.t; may_be_asked : bool }

type t = {
  attempt : int;
  about : about;
  since : since;
  lines : line list;
  progress : progress;
  cursor : int;
}

(* {1 What is asked} *)

let alone account (spec : spec) = { spec with accounts = Some [ account ] }

let of_order (settings : Wire_models.t) name =
  match Models_edit.steps settings (In_order name) with
  | Ok steps -> List.map (fun (step : step) -> step.spec) steps
  | Error _ -> []

let of_step settings (at : Models_edit.at) =
  let now =
    Option.bind (Models_edit.place settings at) (Models_edit.step_at settings at.owner)
  in
  match now with
  | None -> []
  | Some step -> (
      let on (call : call) =
        if call.enabled then Some (alone call.account step.spec) else None
      in
      match List.filter_map on step.calls with
      | [] -> [ step.spec ]
      | _ :: _ as each -> each)

(* A model of the service that a step could call. A server on a computer of one's
   own has what was put there, which the catalog does not know. *)
let first_usable (service : service) (account : account) =
  let is_there (offer : offer) =
    match account.billing with
    | Local -> offer.described
    | Subscription | Api_key -> true
  in
  let usable (offer : offer) =
    offer.takes_tools && Option.is_some offer.window && is_there offer
  in
  Option.map
    (fun (offer : offer) : Wire_model_connections.suggestion ->
      { model = offer.model; effort = None })
    (List.find_opt usable service.offers)

(* The first step that calls the account. While none does, it is asked with a
   model a step could call. *)
let of_account settings suggested name =
  let calls (_, _, (step : step)) =
    Option.is_none step.refusal
    && List.exists (fun (call : call) -> String.equal call.account name) step.calls
  in
  match List.find_opt calls (Models_edit.every_step settings) with
  | Some (_, _, step) -> [ alone name step.spec ]
  | None -> (
      match Models_words.account_named settings name with
      | None -> []
      | Some (service, account) ->
          let model =
            match suggested with
            | Some _ -> suggested
            | None -> first_usable service account
          in
          Option.to_list
            (Option.map
               (fun model -> alone name (Models_edit.plain ~service:service.name model))
               model))

let specs settings since = function
  | Order name -> of_order settings name
  | Step at -> of_step settings at
  | Account name ->
      let suggested =
        match since with
        | Connected { suggested; _ } -> suggested
        | Asked_for | Got_into -> None
      in
      of_account settings suggested name

(* {1 What came of it} *)

let start ~attempt since about specs =
  {
    attempt;
    about;
    since;
    lines = List.map (fun spec -> { spec; outcome = None }) specs;
    progress = (if specs = [] then Over else Asking);
    cursor = 0;
  }

let heard ({ step; outcome } : Wire_model_check.event) t =
  let hear index line =
    if Int.equal index step then { line with outcome = Some outcome } else line
  in
  { t with lines = List.mapi hear t.lines }

let ended ~may_be_asked result t =
  let progress =
    match result with Ok () -> Over | Error why -> Broken { why; may_be_asked }
  in
  { t with progress }

let move by t =
  let last = List.length t.lines - 1 in
  { t with cursor = Int.max 0 (Int.min last (t.cursor + by)) }

let current t = List.nth_opt t.lines t.cursor

(* {1 What can be done about it} *)

let account_of line =
  match line.outcome, line.spec.accounts with
  | Some (Answered { account; _ } | Silent { account; _ }), _ -> Some account
  | (Some (Cannot_be_asked _ | Unread _) | None), Some [ account ] -> Some account
  | (Some (Cannot_be_asked _ | Unread _) | None), (Some ([] | _ :: _ :: _) | None) -> None

let may_get_in line =
  match line.outcome with
  | Some (Silent { why; _ }) -> (
      match why with
      | Signed_out | Not_allowed | Key_refused | No_such_model | Unreachable | Unnamed -> true
      | Client_missing | Used_up | Timed_out | Tools_unused | Not_started -> false)
  | Some (Answered _ | Cannot_be_asked _ | Unread _) | None -> false

type follow_up = Nothing_left | First_order | Into_order of string

let follow_up settings t =
  match t.since with
  | Asked_for | Got_into | Connected { places = { orders = _ :: _; _ }; _ } -> Nothing_left
  | Connected { places = { orders = []; _ }; _ } -> (
      let { Models_rows.used; unused } = Models_rows.orders settings in
      match used @ unused with
      | [] -> First_order
      | first :: _ -> Into_order first.name)
