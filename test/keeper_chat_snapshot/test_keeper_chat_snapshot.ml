(* The rows a MESSAGES_SNAPSHOT declares (RFC-agui-1-0-conformance D3
   「행 → 메시지」). *)

open Agui_json_schema
module Store = Masc.Keeper_chat_store
module Snapshot = Server_keeper_chat_snapshot

let schema_path = "../../apps/fixtures/agui-1.0/schema.json"

let rec remove_tree path =
  if Sys.is_directory path
  then (
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path)
  else Sys.remove path
;;

let with_base_dir f =
  let base_dir =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "keeper-chat-snapshot-%d-%d" (Unix.getpid ()) (Random.bits ()))
  in
  Fun.protect ~finally:(fun () -> if Sys.file_exists base_dir then remove_tree base_dir) (fun () ->
    f base_dir)
;;

(* A message as (role, id, what it says), for comparing lists. *)
let describe : Ag_ui.snapshot_message -> string * string * string = function
  | User_message { id; content } -> "user", id, content
  | Assistant_message { id; content } -> "assistant", id, content
  | Assistant_tool_call { id; tool_call_id; name; arguments } ->
    "tool call", id, Printf.sprintf "%s %s(%s)" tool_call_id name arguments
  | System_message { id; content } -> "system", id, content
;;

let described = Alcotest.(list (triple string string string))

let row ~id ~role ?tool_call_name ?delivery_provenance ?approval_lifecycle content
  : Store.chat_message
  =
  { id
  ; role
  ; content
  ; ts = 1.0
  ; attachments = None
  ; tool_call_id = None
  ; execution_id = None
  ; tool_call_name
  ; surface = None
  ; conversation_id = None
  ; external_message_id = None
  ; workspace_id = None
  ; sender_workspace_id = None
  ; dashboard_sender = None
  ; speaker = None
  ; audio = None
  ; blocks = None
  ; mentions = []
  ; turn_ref = None
  ; reply_capture = None
  ; failure_kind = None
  ; stream_lifecycle = None
  ; approval_lifecycle
  ; delivery_provenance
  ; disposition = Conversation
  ; passive_quote = None
  }
;;

let schema_violations frame =
  let parse text =
    match Json_value.parse text with
    | Ok value -> value
    | Error error -> Alcotest.fail (Json_value.parse_error_to_string error)
  in
  let schema =
    match
      Json_schema.compile (parse (In_channel.with_open_bin schema_path In_channel.input_all))
    with
    | Ok schema -> schema
    | Error error -> Alcotest.fail (Json_schema.compile_error_to_string error)
  in
  match Json_schema.find_def schema "MessagesSnapshotEvent" with
  | None -> Alcotest.fail "the schema copy has no MessagesSnapshotEvent"
  | Some def ->
    Json_schema.validate_def def (parse (Yojson.Safe.to_string (Ag_ui.event_to_json frame)))
    |> List.map (fun (violation : Json_schema.violation) -> violation.at)
;;

let test_a_turn_the_store_wrote () =
  with_base_dir (fun base_dir ->
    let keeper_name = "fixture" in
    Store.append_turn ~base_dir ~keeper_name ~user_content:"run the checks" ~user_attachments:[]
      ~tool_calls:
        [ { Store.call_id = "toolu_1"; execution_id = None; call_name = "shell"
          ; args = {|{"cmd":"ls"}|} }
        ]
      ~assistant_content:"all green" ();
    let rows = Store.load ~base_dir ~keeper_name in
    let id n = (List.nth rows n : Store.chat_message).id in
    let messages = Snapshot.messages_of_rows rows in
    Alcotest.check described "messages"
      [ "user", id 0, "run the checks"
      ; "tool call", id 1, Printf.sprintf {|%s shell({"cmd":"ls"})|} (id 1)
      ; "assistant", id 2, "all green"
      ]
      (List.map describe messages);
    Alcotest.(check (list string)) "violations" []
      (schema_violations (Ag_ui.messages_snapshot ~timestamp:1.0 messages)))
;;

let test_rows_without_a_message_are_left_out () =
  let internal : Keeper_chat_delivery_identity.delivery_provenance =
    let key =
      match Keeper_chat_delivery_identity.Request_id.of_string "op-1" with
      | Ok id -> id
      | Error error -> Alcotest.fail error
    in
    { delivery_key = Operation key; transcript_slot = Autonomous_input_binding [] }
  in
  let approval : Store.approval_lifecycle =
    { approval_id = "approval-1"
    ; tool_name = Some "masc_exec"
    ; phase = Approval_requested
    ; artifact_ref = None
    ; call_summary = None
    ; decided_by = None
    }
  in
  [ row ~id:"r1" ~role:User "hi"
  ; row ~id:"r2" ~role:Request_failure "The provider refused."
  ; row ~id:"r3" ~role:Assistant ~delivery_provenance:internal "bookkeeping"
  ; row ~id:"r4" ~role:Tool "{}"
  ; row ~id:"r5" ~role:System "Keeper resumed."
  ; row ~id:"r6" ~role:Assistant ""
  ; row ~id:"r7" ~role:System ~approval_lifecycle:approval ""
  ; row ~id:"r8" ~role:User ""
  ]
  |> Snapshot.messages_of_rows
  |> List.map describe
  |> Alcotest.check described "messages" [ "user", "r1", "hi"; "system", "r5", "Keeper resumed." ]
;;

let () =
  Alcotest.run "keeper_chat_snapshot"
    [ ( "rows to messages"
      , [ Alcotest.test_case "a turn the store wrote" `Quick test_a_turn_the_store_wrote
        ; Alcotest.test_case "rows without a message are left out" `Quick
            test_rows_without_a_message_are_left_out
        ] )
    ]
;;
