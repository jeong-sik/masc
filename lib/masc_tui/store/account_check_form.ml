open Masc_tui_core
open Masc_tui_protocol

type choice = {
  model : string;
  effort : string option;
  thinking : bool option;
}

let model_key = "ma_verify_model"
let effort_key = "ma_verify_effort"
let thinking_key = "ma_verify_thinking"
let up_to_service = ""
let on = "on"
let off = "off"

let to_choose = function
  | Account_store.Offer (_ :: _ as models) -> Ok models
  | Account_store.Offer [] ->
      Error
        (Say.make
           ~ko:"이 서비스의 모델 가운데 이 계정으로 부를 수 있는 것이 없습니다"
           ~en:"None of the models of this service can be called with this account")
  | Account_store.Offer_no_service ->
      Error
        (Say.make
           ~ko:"이 계정의 서비스가 이 서버의 설정에서 빠졌습니다"
           ~en:"The service of this account is no longer set up on this server")
  | Account_store.Offer_unread ->
      Error
        (Say.make
           ~ko:"이 서비스의 모델을 읽지 못했습니다. 계정 화면에서 [r]로 다시 읽으세요"
           ~en:"The models of this service are not read. Press [r] on the account screen to read them")

let find ~models name =
  List.find_opt
    (fun (entry : Wire_account.person_model) -> String.equal entry.model name)
    models

(* Where nobody says which efforts a model takes, any of them can be tried. *)
let efforts_of (entry : Wire_account.person_model) =
  Option.value entry.efforts ~default:Llm_provider.Reasoning_effort.all_wire_values

let effort_label (entry : Wire_account.person_model) efforts =
  let list = String.concat " · " efforts in
  match entry.efforts with
  | Some _ ->
      Say.make
        ~ko:(Printf.sprintf "추론 강도 (%s)" list)
        ~en:(Printf.sprintf "Effort (%s)" list)
  | None ->
      Say.make
        ~ko:(Printf.sprintf "추론 강도 — 이 모델이 받는지 확인되지 않았습니다 (%s)" list)
        ~en:(Printf.sprintf "Effort — nobody says which ones this model takes (%s)" list)

let field ~key ~label ~required value : Model.modal_form_field =
  { key; label; value; required; secret = false }

let fields ~models name =
  let of_entry entry =
    let efforts = efforts_of entry in
    (if efforts = [] then []
     else
       [ field ~key:effort_key ~label:(effort_label entry efforts) ~required:false up_to_service ])
    @
    if entry.thinking_switch then
      [
        field ~key:thinking_key
          ~label:(Say.make ~ko:"생각하기 (on · off)" ~en:"Thinking (on · off)")
          ~required:false up_to_service;
      ]
    else []
  in
  field ~key:model_key
    ~label:(Say.make ~ko:"검증할 모델" ~en:"Model to check")
    ~required:true name
  :: Option.fold ~none:[] ~some:of_entry (find ~models name)

let is_field key = List.exists (String.equal key) [ model_key; effort_key; thinking_key ]

let offered_of_model ~models modal of_entry =
  Option.fold ~none:[] ~some:of_entry
    (find ~models (Modal_form.modal_field_value ~key:model_key modal))

let choices ~models ~key modal =
  if String.equal key model_key then
    List.map (fun (entry : Wire_account.person_model) -> entry.model) models
  else if String.equal key effort_key then
    up_to_service :: offered_of_model ~models modal efforts_of
  else if String.equal key thinking_key then
    up_to_service
    :: offered_of_model ~models modal (fun (entry : Wire_account.person_model) ->
           if entry.thinking_switch then [ on; off ] else [])
  else []

let choose ~models ~key next (modal : Model.inline_modal_state) =
  let modal = Modal_form.modal_update_active_field (fun _ -> next) modal in
  if String.equal key model_key then { modal with fields = fields ~models next } else modal

let chosen ~models modal =
  let model = Modal_form.modal_field_value ~key:model_key modal in
  let effort = Modal_form.modal_field_value ~key:effort_key modal in
  let thinking = Modal_form.modal_field_value ~key:thinking_key modal in
  let not_offered ~ko ~en = Error (Say.make ~ko ~en) in
  if Option.is_none (find ~models model) then
    not_offered ~ko:"모델은 [←→]로 고르세요" ~en:"Choose the model with [←→]"
  else if not (List.mem effort (choices ~models ~key:effort_key modal)) then
    not_offered ~ko:"추론 강도는 [←→]로 고르세요" ~en:"Choose the effort with [←→]"
  else if not (List.mem thinking (choices ~models ~key:thinking_key modal)) then
    not_offered ~ko:"생각하기는 [←→]로 고르세요" ~en:"Choose thinking with [←→]"
  else
    Ok
      {
        model;
        effort = (if String.equal effort up_to_service then None else Some effort);
        thinking =
          (if String.equal thinking up_to_service then None
           else Some (String.equal thinking on));
      }
