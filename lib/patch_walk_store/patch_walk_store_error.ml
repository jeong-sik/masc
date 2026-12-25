module J = Patch_walk_store_json

type t =
  | Bad_input of string
  | Io of { path : string; detail : string }
  | Corrupt of { path : string; detail : string }
  | Identity_mismatch of { path : string; detail : string }
  | Answer_missing of { path : string }
  | Digest_mismatch of
      { path : string
      ; expected : Agent_core_sha256.t
      ; actual : Agent_core_sha256.t
      }
  | Answer_conflict of { path : string }
  | Answer_off_claim of { receipt_id : string }
  | Receipt_missing of { receipt_id : string }
  | Step_refused of
      { receipt_id : string
      ; at : Patch_walk_laws.receipt
      ; step : Patch_walk_laws.receipt_step
      }
  | Not_settled of { receipt_id : string; at : Patch_walk_laws.receipt }
  | Unknown_recipient of { receipt_id : string; recipient : string }
  | Recipient_not_pending of
      { receipt_id : string
      ; recipient : string
      ; status : Patch_walk_laws.recipient_status
      }
  | Law_disagrees of { receipt_id : string; detail : string }

let to_string = function
  | Bad_input detail -> "walk store: " ^ detail
  | Io { path; detail } -> Printf.sprintf "walk store: %s: %s" path detail
  | Corrupt { path; detail } ->
    Printf.sprintf "walk store: corrupt %s: %s" path detail
  | Identity_mismatch { path; detail } ->
    Printf.sprintf "walk store: %s names another key: %s" path detail
  | Answer_missing { path } ->
    Printf.sprintf "walk store: answer %s does not exist" path
  | Digest_mismatch { path; expected; actual } ->
    Printf.sprintf "walk store: answer %s hashes to %s, expected %s" path
      (Agent_core_sha256.to_hex actual)
      (Agent_core_sha256.to_hex expected)
  | Answer_conflict { path } ->
    Printf.sprintf "walk store: answer %s holds other bytes" path
  | Answer_off_claim { receipt_id } ->
    Printf.sprintf
      "walk store: the answer for %s was written for another input or policy"
      receipt_id
  | Receipt_missing { receipt_id } ->
    Printf.sprintf "walk store: no receipt %s" receipt_id
  | Step_refused { receipt_id; at; step } ->
    Printf.sprintf "walk store: %s is %s and cannot %s" receipt_id
      (J.receipt_to_string at) (J.step_to_string step)
  | Not_settled { receipt_id; at } ->
    Printf.sprintf "walk store: %s is %s, not settled" receipt_id
      (J.receipt_to_string at)
  | Unknown_recipient { receipt_id; recipient } ->
    Printf.sprintf "walk store: %s did not settle with recipient %S"
      receipt_id recipient
  | Recipient_not_pending { receipt_id; recipient; status } ->
    Printf.sprintf "walk store: recipient %S of %s is %s, not pending"
      recipient receipt_id (Patch_walk_names.recipient_status_name status)
  | Law_disagrees { receipt_id; detail } ->
    Printf.sprintf "walk store: the walk laws disagree on %s: %s" receipt_id
      detail

let guard_io ~path f =
  try f () with
  | Sys_error detail -> Error (Io { path; detail })
  | Unix.Unix_error (error, call, arg) ->
    Error
      (Io
         { path
         ; detail =
             Printf.sprintf "%s %s: %s" call arg (Unix.error_message error)
         })

let list_dir ~path =
  guard_io ~path (fun () ->
      match Fs_compat.path_kind ~follow:false path with
      | Fs_compat.Missing -> Ok []
      | Fs_compat.Directory -> Ok (Fs_compat.read_dir path)
      | Fs_compat.Other -> Error (Corrupt { path; detail = "not a directory" }))
