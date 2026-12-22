open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Models_items
open Models_choice

type tools = Its_own | Has_to_have | Not_known

let tools settings choice line =
  match (service_of line).kind with
  | Client -> Its_own
  | Api -> if needs_tools settings choice then Has_to_have else Not_known

(* What has to be written down along with a model. *)
type described =
  | Nothing_new
  | Goes_along of Models_edit.description
  | Has_to_be_asked

let described settings choice line =
  let efforts = efforts_to_state settings choice line in
  match line, listed_as choice line with
  | Offered { offer = { window = Some max_context; takes_tools; _ }; _ }, _ -> (
      match efforts with
      | None -> Nothing_new
      | Some _ -> Goes_along { max_context; tools_support = Some takes_tools; efforts })
  | (Offered _ | Listed _ | Written _), (None | Some { window = None; _ }) -> Has_to_be_asked
  | (Offered _ | Listed _ | Written _), Some { window = Some max_context; takes_tools; _ }
    -> (
      match tools settings choice line, takes_tools with
      | Its_own, _ -> Goes_along { max_context; tools_support = None; efforts }
      | (Has_to_have | Not_known), Some _ ->
          Goes_along { max_context; tools_support = takes_tools; efforts }
      | (Has_to_have | Not_known), None -> Has_to_be_asked)

let new_name (settings : Wire_models.t) named line =
  let is_taken name =
    List.exists (fun (o : order) -> String.equal o.name name) settings.orders
  in
  match named, settings.orders with
  | Some name, _ -> name
  | None, [] -> Models_edit.first_order
  | None, _ :: _ ->
      let model = model_of line in
      (* What follows the maker: [kimi-k3] of [moonshotai/kimi-k3]. *)
      let name =
        match String.rindex_opt model '/' with
        | None -> model
        | Some slash -> String.sub model (slash + 1) (String.length model - slash - 1)
      in
      let rec free nth =
        let numbered = Printf.sprintf "%s-%d" name nth in
        if is_taken numbered then free (nth + 1) else numbered
      in
      if is_taken name then free 2 else name

type decision =
  | Save of Models_edit.t
  | Ask_first of Models_choice.t
  | Same_as_now
  | Nothing_chosen
  | No_window
  | No_tools

(* A step that stays with its service keeps the values it sends along. No value
   goes to another service: each takes its own. *)
let spec_of (choice : Models_choice.t) line : spec =
  let service = (service_of line).name and model = model_of line in
  let effort, thinking =
    match manner choice line with
    | Some (Reasons effort) -> (Some effort, None)
    | Some (Thinks on) -> (None, Some on)
    | Some (Up_to_service | As_each_step_says) | None -> (None, None)
  in
  let accounts = caller choice line in
  match choice.purpose with
  | Change { was; _ } when String.equal was.service service ->
      if String.equal was.model model && keeps_manner choice line was then
        { was with accounts }
      else { was with model; effort; thinking; accounts }
  | Change _ | Add _ | First_of _ | Everywhere _ | Describe _ ->
      { service; model; effort; thinking; accounts; request = [] }

let replacement_of settings (choice : Models_choice.t) line : replacement =
  let service = service_of line in
  let effort, thinking =
    match manner choice line, service.kind with
    | Some As_each_step_says, Api -> (Keep, Keep)
    (* No official client has the switch. *)
    | Some As_each_step_says, Client -> (Keep, Clear)
    (* A model that takes no effort is not given the ones the steps say. *)
    | (Some Up_to_service | None), (Client | Api) -> (Clear, Clear)
    | Some (Reasons effort), (Client | Api) -> (Put effort, Clear)
    | Some (Thinks on), (Client | Api) -> (Clear, Put on)
  in
  {
    service = service.name;
    model = model_of line;
    effort;
    thinking;
    drops_request = choice.drops_values && values settings choice line <> [];
  }

let save settings (choice : Models_choice.t) line describe =
  let call : Models_edit.call = { spec = spec_of choice line; describe } in
  match choice.purpose with
  | Change { was; _ } when describe = None && equal_spec was call.spec -> Same_as_now
  | Change at -> Save (Change_step { at; call })
  | Add owner -> Save (Add_step { owner; call })
  | First_of named -> Save (New_order { name = new_name settings named line; call })
  | Everywhere { service; model } ->
      let with_ = replacement_of settings choice line in
      let same = String.equal with_.service service && String.equal with_.model model in
      let same_manner =
        match manner choice line with
        | Some As_each_step_says | None -> true
        | Some (Up_to_service | Reasons _ | Thinks _) -> false
      in
      if same && same_manner && (not with_.drops_request) && describe = None then
        Same_as_now
      else Save (Replace_model { service; model; with_; describe })
  | Describe { service; model } -> (
      match describe with
      | None -> Same_as_now
      | Some { max_context; tools_support; efforts } ->
          Save
            (Set (Describe_model { service; model; max_context; tools_support; efforts })))

let decide settings (choice : Models_choice.t) =
  match current settings choice, choice.question with
  | None, (Some _ | None) -> Nothing_chosen
  | Some line, None -> (
      match described settings choice line with
      | Nothing_new -> save settings choice line None
      | Goes_along description -> save settings choice line (Some description)
      | Has_to_be_asked -> Ask_first (ask ?said:(listed_as choice line) choice))
  | Some line, Some { window; tools = said } -> (
      let efforts = efforts_to_state settings choice line in
      let with_tools max_context tools_support =
        save settings choice line (Some { max_context; tools_support; efforts })
      in
      match Models_words.read_tokens window, tools settings choice line, said with
      | None, (Its_own | Has_to_have | Not_known), (Some _ | None) -> No_window
      | Some window, Its_own, (Some _ | None) -> with_tools window None
      | Some window, Has_to_have, (Some _ | None) -> with_tools window (Some true)
      | Some window, Not_known, Some _ -> with_tools window said
      | Some _, Not_known, None -> No_tools)
