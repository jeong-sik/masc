type t =
  { content : string
  ; reference : Tool_output.artifact_ref
  }

type refusal =
  | Missing
  | Unreadable of Tool_result.tool_failure_class * string
  | Too_large of { sha256 : Agent_core_sha256.t; actual : int; maximum : int }

(* The store keeps bytes under their hash and no media type. *)
let mime = "application/octet-stream"

let fetch ~base_path sha256 =
  (* The whole result is read and hashed: a host thread's work. *)
  Systhread_host.run ~label:"execute-stored-stdin" (fun () ->
    Tool_blob_store.fetch_bounded
      (Tool_blob_store.create ~base_path)
      ~sha256
      ~max_bytes:Masc_exec.Exec_dispatch.max_sandbox_stdin_bytes)
;;

let stored ~base_path sha256 =
  match fetch ~base_path sha256 with
  | Ok (Some content) ->
    Tool_output.make_artifact_ref
      ~sha256
      ~bytes:(String.length content)
      ~preview:(Tool_blob_store.make_preview content)
      ~mime
    |> Result.map (fun reference -> { content; reference })
    |> Result.map_error (fun error ->
      Unreadable (Tool_result.Policy_rejection, Tool_output.make_error_to_string error))
  | Ok None -> Error Missing
  | Error (Tool_blob_store.Too_large { actual; maximum; path = _ }) ->
    Error (Too_large { sha256; actual; maximum })
  | Error
      (( Tool_blob_store.Owned_read_failed _
       | Tool_blob_store.Invalid_max_bytes _
       | Tool_blob_store.Integrity_mismatch _ ) as error) ->
    Error
      (Unreadable
         ( Keeper_blob_lookup_failure.failure_class Keeper_blob_lookup_failure.Unreadable
         , Tool_blob_store.fetch_error_to_string error ))
;;

let read ~base_path = function
  | None -> Ok None
  | Some sha256 -> stored ~base_path sha256 |> Result.map Option.some
;;
