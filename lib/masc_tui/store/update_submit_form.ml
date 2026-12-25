open Masc_tui_core

type t = { now : Clock.Mono.t; modal : Model.inline_modal_state; m : Model.t }
type sent = (Model.t * Cmd.t list, string) result

let text form key = Modal_form.modal_field_value ~key form.modal
let raw_text form key = Modal_form.modal_field_raw_value ~key form.modal

let optional_text form key =
  match text form key with "" -> None | typed -> Some typed

let priority form key =
  match optional_text form key with
  | None -> Ok None
  | Some typed -> (
      match int_of_string_opt typed with
      | Some priority when priority >= 1 && priority <= 5 -> Ok (Some priority)
      | Some _ | None -> Error "Priority must be an integer between 1 and 5")

let json_object form key ~called =
  match Yojson.Safe.from_string (Option.value (optional_text form key) ~default:"{}") with
  | `Assoc fields -> Ok fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error (String.capitalize_ascii called ^ " must be a JSON object (e.g. {})")
  | exception Yojson.Json_error reason ->
      Error
        (Printf.sprintf "Invalid %s JSON: %s" called
           (Chat_secrets.scrub_secrets_in_text reason))

let required_fields_filled form =
  let blank (field : Model.modal_form_field) =
    field.required && String.equal (String.trim field.value) ""
  in
  match List.find_opt blank form.modal.fields with
  | None -> Ok ()
  | Some field ->
      Error (Printf.sprintf "%s is required" (Say.resolve form.m.lang field.label))

let require met reason = if met then Ok () else Error reason

let expected_workspace form ~before =
  Model.expected_workspace_of form.m
  |> Option.to_result
       ~none:("Server workspace identity must be loaded before " ^ before)

let with_error form reason =
  { form.m with inline_modal = Some { form.modal with error = Some reason } }

let refuse form reason = (with_error form reason, [])

let warn form reason =
  Ok
    ( with_error form (Say.resolve form.m.lang reason)
      |> Model.with_toast ~now:form.now ~level:Model.Toast_warning reason
    , [] )

let post form req =
  Ok
    ( {
        form.m with
        inline_modal = Some { form.modal with submitting = true; error = None };
      }
    , [ Cmd.Http_post { epoch = form.m.epoch; req } ] )

let post_numbered form request =
  let modal_submission_id, m =
    Model.modal_mark_submitting_with_id form.modal form.m
  in
  Ok
    ( m
    , [ Cmd.Http_post { epoch = m.epoch; req = request modal_submission_id } ] )

let close form notice =
  let nav =
    {
      form.m.nav with
      overlay = form.m.nav.return_overlay;
      return_overlay = None;
      filter_focused = false;
    }
  in
  { form.m with nav; inline_modal = None }
  |> Model.with_toast ~now:form.now ~level:Model.Toast_info notice

let close_and_post form notice req =
  Ok (close form notice, [ Cmd.Http_post { epoch = form.m.epoch; req } ])
