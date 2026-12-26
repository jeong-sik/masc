module K = Masc.Keeper_chat_store

module P = Masc.Otel_metric_store

(* The transcript block this suite renders takes its prose from the
   [world.transcript.*] slots of config/prompts/keeper.md, rendered through the
   prompt registry. Loading them into the registry is what
   [Prompt_defaults.init] does below; the registry locates config/prompts
   itself under Dune. *)
let () =
  Masc.Prompt_defaults.init ()
;;

let rec mkdir_p dir =
  if dir = "" || dir = "." || dir = "/" then ()
  else if Sys.file_exists dir then ()
  else begin
    mkdir_p (Filename.dirname dir);
    Unix.mkdir dir 0o755
  end

let temp_base_path prefix =
  Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.bits ()))

let write_file path content =
  mkdir_p (Filename.dirname path);
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () -> really_input_string ic (in_channel_length ic))

let with_eio_fs f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs f

let secret_root_default ~base_dir ~keeper_name =
  Filename.concat
    (Filename.concat
       (Common.masc_dir_from_base_path ~base_path:base_dir)
       "secrets")
    (Workspace_utils.safe_filename keeper_name)

let drop_value reason =
  P.metric_value_or_zero P.metric_persistence_read_drops
    ~labels:[("surface", "keeper_chat_store"); ("reason", reason)]
    ()

let chat_path ~base_dir ~keeper_name =
  Filename.concat
    (Filename.concat
       (Common.masc_dir_from_base_path ~base_path:base_dir)
       "keeper_chat")
    (Workspace_utils_backend_setup.sanitize_namespace_segment keeper_name ^ ".jsonl")

let make_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
         [ ("name", `String name)
         ; ("trace_id", `String ("test-trace-" ^ name))
         ])
  with
  | Ok meta -> meta
  | Error err -> failwith ("meta_of_json failed: " ^ err)

let failure_key value =
  match Keeper_chat_delivery_identity.Request_id.of_string value with
  | Ok id -> Keeper_chat_delivery_identity.Operation id
  | Error detail -> Alcotest.fail detail

(* [Alcotest.(check bool)] prints only [false] when a substring assertion on a
   strict-reader error text fails, so the actual detail is never shown (PR
   #44148 review). Asserting through [Alcotest.failf] prints the detail itself. *)
let check_contains ~name ~needle detail =
  if not (String_util.contains_substring detail needle) then
    Alcotest.failf "%s: %S is missing from %S" name needle detail

let append_failed_request ~base_dir ~keeper_name ~user_content ~user_attachments
    ?surface ?turn_ref ~diagnostic () =
  let delivery_key = failure_key "failure-test-operation" in
  K.append_user_message_once ~base_dir ~keeper_name ~delivery_key
    ~content:user_content ~attachments:user_attachments ?surface ()
  |> Result.get_ok |> ignore;
  K.append_request_failure_once ~base_dir ~keeper_name ~delivery_key
    ~content:diagnostic
    ~route:(Lazy.from_val { K.Row_route.surface; conversation_id = None })
    ?turn_ref () |> Result.get_ok |> ignore

let roles messages =
  List.map (fun (m : K.chat_message) -> K.Role.to_label m.role) messages

let operation_delivery_key value =
  match Keeper_chat_delivery_identity.Request_id.of_string value with
  | Ok request_id -> Keeper_chat_delivery_identity.Operation request_id
  | Error detail -> Alcotest.fail detail

let persisted_provenance_row ~id ~role ~content ~delivery_key ~transcript_slot
    ?execution_id ?tool_call_name () =
  let provenance : Keeper_chat_delivery_identity.delivery_provenance =
    { delivery_key; transcript_slot }
  in
  `Assoc
    ([ "id", `String id
     ; "role", `String role
     ; "content", `String content
     ; "ts", `Float 1.0
     ]
     @ Keeper_chat_delivery_identity.delivery_provenance_fields provenance
     @ Option.fold ~none:[]
         ~some:(fun execution_id -> [ "execution_id", `String execution_id ])
         execution_id
     @ Option.fold ~none:[]
         ~some:(fun tool_call_name ->
           [ "tool_call_name", `String tool_call_name ])
         tool_call_name)
;;
