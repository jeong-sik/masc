(* What the reply leaves out is for the operator to read. The converter keeps
   the document out of these words; only [Corrupt] may quote it. *)
let keep_from_the_reply message detail =
  Log.Server.warn "%s: %s" message detail;
  message
;;

let refused reason =
  let public, message =
    match reason with
    | Document_renderer.Corrupt _ ->
      let message = "document conversion failed" in
      Document_renderer.Corrupt { evidence = message }, message
    | Document_renderer.Empty_document ->
      reason, "document produced no exportable content"
    | Document_renderer.Output_too_large { bytes } ->
      reason, Printf.sprintf "document renderer output exceeded limit (%d bytes)" bytes
  in
  Server_refusal.make
    ~fields:[ "refusal", Document_renderer.refusal_to_json public ]
    Server_refusal.Code.(Draft Document_refused) message

let unavailable reason =
  let open Document_renderer in
  let public, message =
    match reason with
    | Image_missing ->
      reason, "document renderer image is not installed; run `masc document-renderer-setup`"
    | Engine_unreachable (Lane_addon_lifecycle.Unreachable detail) ->
      let message = keep_from_the_reply "container engine unreachable" detail in
      Engine_unreachable (Lane_addon_lifecycle.Unreachable message), message
    | Engine_unreachable (Lane_addon_lifecycle.Identity_unreadable detail) ->
      let message = keep_from_the_reply "container engine identity unreadable" detail in
      Engine_unreachable (Lane_addon_lifecycle.Identity_unreadable message), message
    | Spawn_failed detail ->
      let message = keep_from_the_reply "document renderer could not start" detail in
      Spawn_failed message, message
    | Timed_out -> reason, "document renderer timed out while processing document"
    | Output_invalid detail ->
      let message = keep_from_the_reply "document renderer produced invalid output" detail in
      Output_invalid message, message
    | Cancelled -> reason, "document renderer request was cancelled"
  in
  let code, recovery =
    match public with
    | Image_missing ->
      ( Server_refusal.Code.Image_missing
      , [ "setup_command", `String "masc document-renderer-setup" ] )
    | Engine_unreachable _ | Spawn_failed _ | Timed_out | Output_invalid _ | Cancelled ->
      Server_refusal.Code.Renderer_unavailable, []
  in
  Server_refusal.make
    ~fields:(("unavailable", unavailable_to_json public) :: recovery)
    (Server_refusal.Code.Draft code) message
