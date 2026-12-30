(* A request to the editor keeps its time limit only when it has a clock. *)

let http_ok = 200

let saved_file file =
  match
    Result.bind (Eio_context.get_clock ()) (fun clock ->
      Masc_http_client.get_response_sync
        ~clock
        ~timeout_sec:Masc_http_client.default_request_timeout_sec
        ~max_body_bytes:(Attachment_store.max_bytes ())
        ~url:(Uri.to_string file)
        ~headers:[]
        ())
  with
  | Error detail -> Error ("the editor did not hand over the file: " ^ detail)
  | Ok { Masc_http_client.status; body = _; headers = _ } when status <> http_ok ->
    Error (Printf.sprintf "the editor answered %d for the saved file" status)
  | Ok { Masc_http_client.body; status = _; headers = _ } -> Ok body
;;

module Names = Map.Make (String)

let trials : Agent_core_sha256.t Names.t Atomic.t = Atomic.make Names.empty

let rec change_trials change =
  let now = Atomic.get trials in
  if not (Atomic.compare_and_set trials now (change now)) then change_trials change
;;

let workbook_of_trial name = Names.find_opt name (Atomic.get trials)

let with_trial document use =
  let name = Random_id.hex ~bytes:Agent_core_sha256.digest_size in
  change_trials (Names.add name document);
  Fun.protect ~finally:(fun () -> change_trials (Names.remove name)) (fun () -> use name)
;;

(* The workbooks measured for D4 of the design took one to two seconds. The
   editor's own limit is minutes, longer than a person waits to be warned. *)
let trial_timeout_sec = 60.

let saved_unchanged ~secret ~editor ~masc name =
  match
    Result.bind (Eio_context.get_clock ()) (fun clock ->
      Masc_http_client.post_response_sync
        ~clock
        ~timeout_sec:trial_timeout_sec
        ~url:(Office_editor.Trial.service ~editor)
        ~headers:[ "content-type", "application/json"; "accept", "application/json" ]
        ~body:(Office_editor.Trial.order ~secret ~masc name)
        ())
  with
  | Error detail -> Error ("the editor did not try to save the file: " ^ detail)
  | Ok { Masc_http_client.status; body = _; headers = _ } when status <> http_ok ->
    Error (Printf.sprintf "the editor answered %d when asked to save the file" status)
  | Ok { Masc_http_client.body; status = _; headers = _ } ->
    Result.bind (Office_editor.Trial.saved ~editor body) saved_file
;;

type trial_error =
  | Not_saved of string
  | Not_compared of Document_renderer.export_error

let losses ?runner ~secret ~editor ~masc ~base_path ~document ~before () =
  match with_trial document (saved_unchanged ~secret ~editor ~masc) with
  | Error detail -> Error (Not_saved detail)
  | Ok after ->
    Document_renderer.workbook_losses ?runner ~base_path ~before ~after ()
    |> Result.map_error (fun error -> Not_compared error)
;;
