open Wire_models
open Json_decode_fields

type model = {
  model : string;
  window : int option;
  takes_tools : bool option;
  takes_images : bool option;
  efforts : effort list option;
  thinking_switch : bool;
}

type answer = Models of model list | Settings_changed | Declined of Wire_models_answer.refusal list

open Result.Syntax
let path = "/api/v1/runtime/models/listed"
module Listing = Runtime_model_listing_result
type request = Listing.identity

let prepare ~revision ~account : request =
  { account; listing_id = Random_id.uuid_v7 (); source_revision = revision }

let body = Listing.request

let model (row : Listing.model) =
  let level token =
    effort_of_token token |> Option.to_result ~none:"unknown effort in model listing"
  in
  let+ efforts =
    match row.efforts with
    | None -> Ok None
    | Some names -> Result.map Option.some (decode_list "efforts" level names)
  in
  { model = row.model;
    window = row.window;
    takes_tools = row.takes_tools;
    takes_images = row.takes_images;
    efforts;
    thinking_switch = row.thinking_switch }

let decode request ~status json =
  let* () = if status = 200 then Ok () else Error "unexpected model listing status" in
  let* items = Listing.read request json in
  let+ models = decode_list "models" model items in
  Models models

let decode_declined ~status json =
  let* answer = Wire_models_answer.decode_declined ~status json in
  match answer with
  | Refused refusals -> Ok (Declined refusals)
  | Revision_conflict -> Ok Settings_changed
  | Saved _ -> Error "code: nothing was to be saved"
