open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Models_items
open Models_choice

type ability = Its_own | Has_to_have | Not_known

let ability need settings choice line =
  match (service_of line).kind with
  | Client -> Its_own
  | Api -> if has_to settings choice line need then Has_to_have else Not_known

let tools = ability Tools
let images = ability (Images Reads_images)

(* What goes out about images when nobody is asked. What the settings say
   already is not said again. *)
let images_to_state settings choice line =
  match images settings choice line, line with
  | Its_own, _ | (Has_to_have | Not_known), Offered { offer = { takes_images = Some _; _ }; _ }
    ->
      None
  | (Has_to_have | Not_known), (Offered _ | Listed _ | Written _) ->
      (said_so_far choice line).images

(* What has to be written down along with a model. *)
type described =
  | Nothing_new
  | Goes_along of Models_edit.description
  | Has_to_be_asked

let origin (settings : Wire_models.t) choice line : Models_edit.listing =
  match listed_as choice line with Some _ -> Listed_on settings.revision | None -> Unlisted

let what_is_known settings choice line ~is_refused =
  let efforts = efforts_to_state settings choice line in
  let images_support = images_to_state settings choice line in
  let goes_along max_context tools_support =
    Goes_along { max_context; tools_support; efforts; images_support; listing = origin settings choice line }
  in
  let said = said_so_far choice line in
  (* Changing accounts or reasoning on an accepted step does not declare
     capabilities for the model. New uses and refused steps still need them. *)
  let keeps_step =
    match choice.purpose with
    | Change _ -> is_present choice line && efforts = None && not is_refused
    | Add _ | New_order _ | Everywhere _ | Describe _ -> false
  in
  if keeps_step then Nothing_new
  else if (images settings choice line = Has_to_have && said.images <> Some true)
     || (tools settings choice line = Has_to_have && said.tools <> Some true)
  then Has_to_be_asked
  else match line, listed_as choice line with
  | Offered { offer = { window = Some max_context; takes_tools; _ }; _ }, _ ->
      if efforts = None && images_support = None then Nothing_new
      else goes_along max_context (Some takes_tools)
  | (Offered _ | Listed _ | Written _), (None | Some { window = None; _ }) -> Has_to_be_asked
  | (Offered _ | Listed _ | Written _), Some { window = Some max_context; _ }
    -> (
      match tools settings choice line, said.tools with
      | Its_own, _ -> goes_along max_context None
      | (Has_to_have | Not_known), Some _ -> goes_along max_context said.tools
      | (Has_to_have | Not_known), None -> Has_to_be_asked)

let new_name (settings : Wire_models.t) ~first =
  (* The server takes no two names that differ only in case. *)
  let is_taken name =
    let is_it (o : order) =
      String.equal (String.lowercase_ascii o.name) (String.lowercase_ascii name)
    in
    List.exists is_it settings.orders
  in
  if settings.orders = [] then Models_edit.first_order
  else
    let name = without_maker first in
    let rec free nth =
      let numbered = Printf.sprintf "%s-%d" name nth in
      if is_taken numbered then free (nth + 1) else numbered
    in
    if is_taken name then free 2 else name

let no_match = Say.make ~ko:"일치하는 모델이 없습니다." ~en:"No matching model."

(* Why a model that was named is not among the lines. *)
let does_not_take choice line =
  let model = Models_items.model_of line in
  match (typed choice line).effort, known_size choice line with
  | Some effort, _ when not (takes_effort choice line effort) ->
      let effort = effort_token effort in
      Say.make
        ~ko:(Printf.sprintf "%s 모델은 추론 강도 %s를 지원하지 않습니다." model effort)
        ~en:(Printf.sprintf "%s does not support reasoning effort %s." model effort)
  | (Some _ | None), Some size ->
      let size = Models_words.tokens size in
      Say.make
        ~ko:
          (Printf.sprintf "%s 모델의 컨텍스트는 %s입니다. 컨텍스트 상한은 순서의 설정에서 정합니다."
             model size)
        ~en:
          (Printf.sprintf
             "The context of %s is %s. A limit is set in the settings of the order." model size)
  | (Some _ | None), None -> no_match

let not_found settings choice =
  Option.fold ~none:no_match
    ~some:(does_not_take choice)
    (passed_over settings choice)

let why_nothing settings choice =
  if choice.focus = Choice_changed then
    Say.make ~ko:"목록이나 설정이 바뀌었습니다. 방향키로 다시 선택하세요."
      ~en:"The list or settings changed. Choose again with the arrow keys."
  else if choice.focus = Listing_expired then
    match remaining_order choice with
    | Some _ ->
        Say.make ~ko:"설정이 바뀌어 이전 목록이 만료됐습니다. 다시 조회하거나 Tab으로 남은 순서를 확인하세요."
          ~en:"The listing expired. Look up models again or press Tab to review the remaining order."
    | None ->
        Say.make ~ko:"설정이 바뀌어 이전 목록이 만료됐습니다. 다시 조회해 선택하세요."
          ~en:"Settings changed. The listing expired. Look up models again."
  else
    match items settings choice with
    | [] -> not_found settings choice
    | Line (Written _) :: _ ->
        Say.make ~ko:"목록에 없는 모델입니다. 방향키로 제공자를 고르거나 모델 앞에 제공자 ID를 입력하세요."
          ~en:"Unlisted model. Choose a service with the arrow keys or type its ID before the model."
    | More _ :: _ ->
        Say.make ~ko:"방향키로 목록을 조회할 계정이나 사용할 제공자를 선택하세요."
          ~en:"Use the arrow keys to choose an account to query or a service to call."
    | Line (Listed _ | Offered _) :: _ ->
        Say.make ~ko:"방향키로 고르거나 제공자 ID와 모델 ID를 함께 입력하세요."
          ~en:"Choose with the arrow keys or enter the service ID and full model ID."

type decision =
  | Save of Models_edit.t
  | Make of { first : chosen; next : chosen list }
  | Ask_first of Models_choice.t
  | Same_as_now
  | Nothing_chosen
  | No_window
  | No_tools
  | No_images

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
  | Change _ | Add _ | New_order _ | Everywhere _ | Describe _ ->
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
  | New_order { chosen; _ } -> (
      let last = { call; limit = typed_limit choice line } in
      match chosen with
      | [] -> Make { first = last; next = [] }
      | first :: next -> Make { first; next = next @ [ last ] })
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
      | Some { max_context; tools_support; efforts; images_support; listing = _ } ->
          Save
            (Set
               (Describe_model
                  { service; model; max_context; tools_support; efforts; images_support })))

(* The server goes past the step as it is. *)
let is_refused settings (choice : Models_choice.t) line =
  match choice.purpose with
  | Change at when is_present choice line ->
      Option.bind (Models_edit.place settings at) (Models_edit.step_at settings at.owner)
      |> Option.fold ~none:false ~some:(fun (step : step) -> Option.is_some step.refusal)
  | Change _ | Add _ | New_order _ | Everywhere _ | Describe _ -> false

(* What stands and is called needs nothing written down. *)
let described settings choice line =
  let is_refused = is_refused settings choice line in
  if Option.is_some (typed_size choice line) then Has_to_be_asked
  else if (not is_refused) && save settings choice line None = Same_as_now then Nothing_new
  else what_is_known settings choice line ~is_refused

type facts = {
  size : int option;
  uses_tools : bool option;
  takes_efforts : effort list option;
  reads_images : bool option;
}

(* As the open question has it by now. *)
let answered settings choice line ({ window; tools = said; images = reads } : question) =
  let stated ability said =
    match ability with Its_own -> None | Has_to_have | Not_known -> said
  in
  {
    size = Models_words.read_tokens window;
    uses_tools = stated (tools settings choice line) said;
    takes_efforts = efforts_to_state settings choice line;
    reads_images = stated (images settings choice line) reads;
  }

let facts settings (choice : Models_choice.t) line =
  match choice.question, described settings choice line with
  | Some asked, _ -> Some (answered settings choice line asked)
  | None, Goes_along { max_context; tools_support; efforts; images_support; listing = _ } ->
      Some
        {
          size = Some max_context;
          uses_tools = tools_support;
          takes_efforts = efforts;
          reads_images = images_support;
        }
  | None, Has_to_be_asked when Option.is_some (typed_size choice line) ->
      Some (answered settings choice line (said_so_far choice line))
  | None, (Nothing_new | Has_to_be_asked) -> None

let answer settings choice line asked =
  let { size; uses_tools; takes_efforts; reads_images } =
    answered settings choice line asked
  in
  match size, tools settings choice line, uses_tools with
  | None, (Its_own | Has_to_have | Not_known), (Some _ | None) -> No_window
  | Some _, Not_known, None
  | Some _, Has_to_have, (Some false | None) -> No_tools
  | Some _, (Its_own | Has_to_have | Not_known), (Some _ | None)
    when images settings choice line = Has_to_have && reads_images <> Some true ->
      No_images
  | Some max_context, (Its_own | Has_to_have | Not_known), (Some _ | None) ->
      save settings choice line
        (Some
           {
             max_context;
             tools_support = uses_tools;
             efforts = takes_efforts;
             images_support = reads_images;
             listing = origin settings choice line;
           })

let decide settings (choice : Models_choice.t) =
  match current settings choice, choice.question with
  | None, (Some _ | None) -> (
      match ready choice with
      | Some (first, next) -> Make { first; next }
      | None -> Nothing_chosen)
  | Some line, Some asked -> answer settings choice line asked
  | Some line, None -> (
      match described settings choice line with
      | Nothing_new -> save settings choice line None
      | Goes_along description -> save settings choice line (Some description)
      | Has_to_be_asked -> (
          let said = said_so_far choice line in
          let ask_first = Ask_first (ask ~said choice) in
          match typed_size choice line with
          | None -> ask_first
          | Some _ -> (
              (* The size was typed along, so only what is left is asked. *)
              match answer settings choice line said with
              | No_window | No_tools | No_images -> ask_first
              | (Save _ | Make _ | Ask_first _ | Same_as_now | Nothing_chosen) as decision ->
                  decision)))

let new_order settings ~first ~next ~for_everybody : Models_edit.t =
  New_order
    {
      name = new_name settings ~first:first.call.spec.model;
      first = first.call;
      next = List.map (fun (chosen : chosen) -> chosen.call) next;
      limit = Models_choice.limit (List.map (fun (chosen : chosen) -> chosen.limit) (first :: next));
      for_everybody;
    }
