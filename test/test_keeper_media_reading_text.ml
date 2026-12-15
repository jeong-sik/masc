(** [builtin.text]: a text attachment reaches the turn whole up to 256 KiB
    and is refused whole above it, while the file stays in the attachment
    store (RFC a-keeper-answers-slack-with-rich-blocks-and-files §3.5). *)
open Alcotest
open Masc
module Reading = Keeper_media_reading

let csv_mime = "text/csv"
let rfc_bound = 256 * 1024

let resolve =
  Reading.production_readers
    ~base_path:(Filename.get_temp_dir_name ())
    ~account_request:Runtime_account_access.Operator_call
;;

let media_store_with raw =
  let media_store = Agent_core.History.Memory_store.create () in
  match media_store.put ~media_type:csv_mime ~raw with
  | Ok stored -> media_store, stored
  | Error error -> fail (Agent_core.Error.to_string (Agent_core.Error.Media error))
;;

let read raw =
  let media_store, stored = media_store_with raw in
  let projector = Reading.projector ~media_store ~keeper_name:"text-reader" ~resolve () in
  Reading.read_stored projector ~kind:Reading.Document ~media_type:csv_mime stored
;;

(* "a,b\n" repeated: a CSV of exactly [size] bytes. *)
let csv_of_size size = String.init size (fun i -> "a,b\n".[i mod 4])

let test_bound () =
  check int "the RFC fixes 256 KiB" rfc_bound Reading.max_inline_text_bytes;
  let at_bound = csv_of_size rfc_bound in
  (match read at_bound with
   | Reading.Read reading ->
     check string "reader" "builtin.text" reading.reader.id;
     check bool "the whole text, not a prefix" true (String.equal at_bound reading.text)
   | Reading.Unavailable failure ->
     failf "256 KiB refused: %s" (Reading.failure_to_string failure)
   | Reading.Pending _ -> fail "256 KiB pending");
  match read (csv_of_size (rfc_bound + 1)) with
  | Reading.Unavailable
      (Reading.Reader_failed
         { reason = Reading.Text_refused (Reading.Output_too_large { bytes; maximum }); _ }
       as failure) ->
    check int "refused size" (rfc_bound + 1) bytes;
    check int "bound" rfc_bound maximum;
    check string "turn reason" "text_output_too_large" (Reading.failure_to_string failure)
  | Reading.Unavailable failure ->
    failf "256 KiB + 1 refused for another reason: %s" (Reading.failure_to_string failure)
  | Reading.Read _ -> fail "256 KiB + 1 was read"
  | Reading.Pending _ -> fail "256 KiB + 1 pending"
;;

let block_texts blocks =
  List.filter_map
    (function
      | Agent_core.Types.Text text -> Some text
      | Agent_core.Types.Thinking _ | Agent_core.Types.ReasoningDetails _
      | Agent_core.Types.RedactedThinking _ | Agent_core.Types.ToolUse _
      | Agent_core.Types.ToolReference _ | Agent_core.Types.ToolResult _
      | Agent_core.Types.Image _ | Agent_core.Types.Document _
      | Agent_core.Types.Audio _ -> None)
    blocks
;;

let contains ~needle haystack = Option.is_some (String_util.find_substring haystack needle)

(* An uploaded CSV over the bound: the turn names the file, its size, its
   attachment id and the refusal, and the attachment store still holds it. *)
let rec remove_tree path =
  if Sys.is_directory path
  then (
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path)
  else Sys.remove path
;;

let test_turn_names_a_refused_file () =
  let base_path = Unix.realpath (Filename.temp_dir "text-reader-" "") in
  Fun.protect ~finally:(fun () -> remove_tree base_path) @@ fun () ->
  let raw = csv_of_size (rfc_bound + 1) in
  let attachments = Attachment_store.create ~base_path in
  let meta =
    match
      Attachment_store.put
        ~declared_mime:csv_mime
        ~filename:"scores.csv"
        ~origin:Attachment_store.User_upload
        ~created_by:"alice"
        ~retention:Attachment_store.Durable
        attachments
        ~bytes:raw
    with
    | Ok meta -> meta
    | Error error -> fail (Attachment_store.put_error_to_string error)
  in
  let media_store = Agent_core.History.Memory_store.create () in
  let block : Keeper_multimodal_input.user_media_block =
    { attachment_id = meta.id; name = "scores.csv"; mime_type = ""; size = None }
  in
  let blocks =
    match
      Keeper_multimodal_input.to_agent_core_blocks
        ~base_path
        ~media_store
        ~attachments:[]
        [ Keeper_multimodal_input.User_document block ]
    with
    | Ok blocks -> blocks
    | Error error -> fail (Keeper_multimodal_input.input_error_to_string error)
  in
  let projected, _ =
    Reading.project_blocks
      ~media_store
      ~keeper_name:"text-reader"
      ~needs_projection:(fun (_ : Reading.kind) -> false)
      ~resolve
      blocks
  in
  let turn = String.concat "\n" (block_texts projected) in
  List.iter
    (fun needle -> check bool needle true (contains ~needle turn))
    [ "\"name\":\"scores.csv\""
    ; Printf.sprintf "\"attachment_id\":\"%s\"" meta.id
    ; Printf.sprintf "\"bytes\":%d" (rfc_bound + 1)
    ; "text_output_too_large"
    ];
  check int "only the naming block and the refusal" 2 (List.length (block_texts projected));
  match Attachment_store.get_bytes attachments ~id:meta.id with
  | Ok (Some kept) -> check bool "the file stays in the store" true (String.equal raw kept)
  | Ok None -> fail "the refused file left the store"
  | Error error -> fail (Attachment_store.get_error_to_string error)
;;

let () =
  run
    "keeper_media_reading_text"
    [ ( "builtin.text"
      , [ test_case "256 KiB read, 256 KiB + 1 refused whole" `Quick test_bound
        ; test_case "the turn names a refused file" `Quick test_turn_names_a_refused_file
        ] )
    ]
;;
