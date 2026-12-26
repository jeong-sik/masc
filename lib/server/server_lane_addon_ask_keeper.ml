open Result.Syntax

(* A question has one answer, so its message has one identity. [asked_at]
   tells apart two questions with one id, which a package can ask when its
   question log was removed in between. *)
let operation_id (ask : Lane_addon_asks.ask) =
  `List [ `String ask.declaration_id; `String ask.ask_id; `Float ask.asked_at ]
  |> Yojson.Safe.to_string
  |> Agent_core_sha256.hex
  |> Printf.sprintf "addon-answer-%s"
  |> Keeper_chat_operation.Operation_id.of_string
;;

let submit ~state ~keeper_name ~principal ~pat_binding ask answers =
  let* operation_id = operation_id ask in
  match
    Server_person_message.submit ~state ~keeper_name ~principal ~pat_binding ~operation_id
      ~text:(Lane_addon_ask_message.text ask answers)
  with
  | Ok (_ : Keeper_operation_inventory.operation_acceptance) -> Ok ()
  | Error refusal ->
    let public =
      Server_routes_http_keeper_stream.submit_refusal ~keeper_name
        ~operation_id:(Keeper_chat_operation.Operation_id.to_string operation_id) refusal
    in
    Error public.Server_keeper_chat_public_error.message
;;

let tell ~state ~caller ~principal ~pat_binding (ask : Lane_addon_asks.ask) answers =
  match ask.asked_for with
  | None -> None
  | Some { Lane_addon_asks.keeper; called } ->
    let keeper_name = Keeper_id.Keeper_name.to_string keeper in
    let told =
      let* () = if called then Ok () else Error Lane_addon_asks.not_called in
      let* () =
        Keeper_access.judge_named_keeper ~caller ~scope:Keeper_access_scope.Private_mutate
          ~allow_unregistered_for_admin:false ~keeper:keeper_name
        |> Result.map_error Keeper_access.refusal_to_string
      in
      submit ~state ~keeper_name ~principal ~pat_binding ask answers
    in
    (match told with
     | Ok () -> ()
     | Error detail ->
       Log.Keeper.warn ~keeper_name
         "the answer to installation question %S of %S did not reach the Keeper: %s" ask.ask_id
         ask.declaration_id detail);
    Some (keeper, told)
;;
