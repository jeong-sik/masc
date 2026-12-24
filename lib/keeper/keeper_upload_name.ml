let positional ~index mime_type =
  let extension = Attachment_store.mime_of_string mime_type
    |> Option.fold ~none:".bin" ~some:Attachment_store.extension_of_mime in
  Printf.sprintf "file-%d%s" index extension
;;

let resolve ~redact ~index ~mime_type filename =
  match Option.bind filename (fun name -> Attachment_store.sanitize_filename (redact name)) with
  | Some name -> name
  | None -> positional ~index mime_type
;;
