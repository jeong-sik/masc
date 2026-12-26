(* A write to the preview a Keeper's turns answer shows tells
   that workspace's turns readers, at most once per interval for a burst. *)

open Alcotest
open Masc

(* Long enough for the fiber to wake on an idle machine. *)
let signal_wait_s = 5.0

(* Several intervals: a second send for one burst would land inside it. *)
let quiet_wait_s = Server_turn_preview_broadcast.post_interval_s *. 4.0

let ignore_writes ~base_path:_ ~keeper_name:_ = ()

(* The turns answer reads a preview only for the Owner slot that owns it. *)
let reset_owned ~base_path keeper_name =
  Keeper_turn_preview_owner.with_owner ~interrupt_token:(Keeper_interrupt_token.fresh ())
    ~observation:(Keeper_turn_preview_owner.create_turn_observation ()) (fun () ->
      Keeper_turn_preview.reset ~base_path ~keeper_name ~execution_scope:None ~turn_ref:None
        ~now:(Unix.gettimeofday ()) ~redaction:Keeper_secret_redaction.empty)
;;

let reset_unowned ~base_path keeper_name =
  Keeper_turn_preview.reset ~base_path ~keeper_name ~execution_scope:None ~turn_ref:None
    ~now:(Unix.gettimeofday ()) ~redaction:Keeper_secret_redaction.empty
;;

(* The before-tool hook: a call starts here and stays open until it returns. *)
let note_tool writer tool =
  Keeper_turn_preview.note_tool_started ~writer:(Some writer) ~now:(Unix.gettimeofday ())
    ~tool_use_id:None ~tool_name:tool ~cohort:None ~reach:None

let test_only_the_shown_writer_reports () =
  (* An Owner slot is a fiber binding, so the writers run in Eio. *)
  Eio_main.run @@ fun _env ->
  let heard = ref [] in
  Keeper_turn_preview_signal.install (fun ~base_path ~keeper_name ->
    heard := (base_path, keeper_name) :: !heard);
  Fun.protect ~finally:(fun () -> Keeper_turn_preview_signal.install ignore_writes) (fun () ->
    let base_path = "turn-preview-announce" in
    let unowned = reset_unowned ~base_path "alpha" in
    note_tool unowned "read_file";
    check int "a preview outside an Owner slot reports nothing" 0 (List.length !heard);
    let first = reset_owned ~base_path "alpha" in
    check int "installing a preview reports it" 1 (List.length !heard);
    note_tool first "read_file";
    check int "a note on the shown preview reports it" 2 (List.length !heard);
    let second = reset_owned ~base_path "alpha" in
    check int "a newer preview reports itself" 3 (List.length !heard);
    note_tool first "write_file";
    check int "a note on the older preview reports nothing" 3 (List.length !heard);
    note_tool second "write_file";
    check (list (pair string string)) "every report names the workspace and Keeper"
      [ base_path, "alpha"; base_path, "alpha"; base_path, "alpha"; base_path, "alpha" ]
      !heard)
;;

let store_keeper config keeper_name =
  let meta =
    match Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper_name; "trace_id", `String ("trace-" ^ keeper_name);
                "activation_mode", `String "manual" ])
    with
    | Ok meta -> meta
    | Error detail -> fail detail
  in
  match Keeper_meta_store.replace_snapshot config meta with
  | Ok () -> ()
  | Error detail -> fail detail
;;

let test_a_burst_is_sent_once_after_the_interval () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  let base_path = Unix.realpath (Filename.temp_dir "turn-preview-announce-" "") in
  let config = Workspace.default_config base_path in
  let keeper_name = "alpha" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_turn_preview_signal.install ignore_writes;
      Fs_compat.remove_tree base_path)
    (fun () ->
      ignore (Workspace.init config ~agent_name:None);
      store_keeper config keeper_name;
      let secret = "preview-announcement-fixture-secret" in
      let secret_file = Filename.concat base_path "test-secret" in
      Out_channel.with_open_bin secret_file (fun out -> output_string out (secret ^ "\n"));
      let redaction =
        Keeper_secret_redaction.snapshot_with_additional_secret_files
          ~redact_identity_scalars:true ~additional_secret_files:[ secret_file ]
          ~base_path ~keeper_name
      in
      let heard = Eio.Stream.create max_int in
      let id = "turn-preview-announce" in
      Sse.subscribe_external ~may_read:(fun _ -> true) ~id
        ~callback:(fun (event : Sse.external_event) ->
          match Json_util.assoc_string_opt "type" event.ext_payload with
          | Some kind
            when String.equal kind Keeper_turn_preview_signal.changed_event ->
            Eio.Stream.add heard event.ext_payload
          | Some _ | None -> ())
        ();
      Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () ->
        Eio.Switch.run @@ fun sw ->
        Eio_context.with_test_env ~net:(Eio.Stdenv.net env) ~clock
          ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw @@ fun () ->
        (match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None
           config with
         | Ok _ -> ()
         | Error err -> fail (Keeper_owner_registry.install_error_to_string err));
        let owner =
          match Keeper_owner_registry.get ~base_path ~keeper_name with
          | Ok owner -> owner
          | Error err -> fail (Keeper_owner_registry.lookup_error_to_string err)
        in
        Server_turn_preview_broadcast.install ~sw ~clock;
        let expect_one label =
          match Eio.Time.with_timeout clock signal_wait_s (fun () -> Ok (Eio.Stream.take heard)) with
          | Ok event -> event
          | Error `Timeout -> failf "%s: no preview signal" label
        in
        let expect_quiet label =
          match Eio.Time.with_timeout clock quiet_wait_s (fun () -> Ok (Eio.Stream.take heard)) with
          | Ok event -> failf "%s: a second signal: %s" label (Yojson.Safe.to_string event)
          | Error `Timeout -> ()
        in
        let observe_turn () =
          let open Yojson.Safe.Util in
          let token =
            match Keeper_owner.turn_in_flight owner with
            | Some slot -> Keeper_interrupt_token.to_string slot.interrupt_token
            | None -> fail "maintenance must hold the registered Owner slot"
          in
          let writer =
            Keeper_turn_preview.reset ~base_path ~keeper_name ~execution_scope:None
              ~turn_ref:None ~now:(Unix.gettimeofday ()) ~redaction
          in
          let first = expect_one "a new preview is sent at once" in
          check string "the announcement names the Keeper" keeper_name
            (first |> member "name" |> to_string);
          check string "its key matches the current Owner slot"
            Digest.BLAKE256.(to_hex (string token))
            (first |> member "observation" |> member "owner_key" |> to_string);
          let text = "before " ^ secret ^ " after" in
          Keeper_turn_preview.note_text ~writer:(Some writer) ~now:(Unix.gettimeofday ()) text;
          note_tool writer "read_file";
          note_tool writer "write_file";
          note_tool writer "list_files";
          let latest = expect_one "the burst is sent when the interval ends" in
          let preview event = event |> member "observation" |> member "preview" in
          let revision event = preview event |> member "revision" |> to_int in
          check bool "the snapshot revision advances" true (revision latest > revision first);
          check string "the burst carries its latest tool" "list_files"
            (preview latest |> member "last_tool" |> to_string);
          check string "the burst carries redacted preview text"
            (Keeper_secret_redaction.redact_text redaction text)
            (preview latest |> member "text_tail" |> to_string);
          let wire = Yojson.Safe.to_string latest in
          List.iter (fun value ->
            check bool "the wire hides the exact credential" false
              (String_util.contains_substring wire value))
            [ token; Keeper_owner.chat_control_token owner; secret ];
          expect_quiet "the burst is sent once";
          let reason = "provider refused input" in
          Keeper_turn_preview.note_failure ~writer:(Some writer) ~now:(Unix.gettimeofday ())
            ~runtime_id:"preview-fixture" (reason ^ " containing " ^ secret);
          let failure = expect_one "the provider failure is sent" in
          let failed_preview = preview failure in
          check string "the observer sees the failure activity" "failed"
            (failed_preview |> member "activity" |> to_string);
          let status = failed_preview |> member "status_text" |> to_string in
          check bool "the observer can read the failure reason" true
            (String_util.contains_substring status reason);
          check bool "the failure excludes the exact Keeper secret" false
            (String_util.contains_substring (Yojson.Safe.to_string failure) secret)
        in
        match Keeper_owner.run_maintenance_if_idle owner observe_turn with
        | Ok (`Ran ()) -> ()
        | Ok (`Busy _) -> fail "the registered Owner should be idle"
        | Error err -> fail (Keeper_owner_error.error_to_string err)))
;;

type said =
  | Sent of string
  | Heard of string

(* A reader that waits for each announcement hears one Keeper before the next
   is sent, although both changed at once. *)
let test_a_reader_has_a_turn_between_two_keepers () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  let base_path = Unix.realpath (Filename.temp_dir "turn-preview-turns-" "") in
  let config = Workspace.default_config base_path in
  let keeper_names = [ "alpha"; "beta" ] in
  Fun.protect
    ~finally:(fun () ->
      Keeper_turn_preview_signal.install ignore_writes;
      Fs_compat.remove_tree base_path)
    (fun () ->
      ignore (Workspace.init config ~agent_name:None);
      List.iter (store_keeper config) keeper_names;
      let said = ref [] in
      let sent = Eio.Stream.create max_int in
      let id = "turn-preview-turns" in
      Sse.subscribe_external ~may_read:(fun _ -> true) ~id
        ~callback:(fun (event : Sse.external_event) ->
          match
            ( Json_util.assoc_string_opt "type" event.ext_payload
            , Json_util.assoc_string_opt "name" event.ext_payload )
          with
          | Some kind, Some keeper_name
            when String.equal kind Keeper_turn_preview_signal.changed_event ->
            said := Sent keeper_name :: !said;
            Eio.Stream.add sent keeper_name
          | (Some _ | None), (Some _ | None) -> ())
        ();
      Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () ->
        Eio.Switch.run @@ fun sw ->
        Eio_context.with_test_env ~net:(Eio.Stdenv.net env) ~clock
          ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw @@ fun () ->
        (match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None
           config with
         | Ok _ -> ()
         | Error err -> fail (Keeper_owner_registry.install_error_to_string err));
        Server_turn_preview_broadcast.install ~sw ~clock;
        Eio.Fiber.fork_daemon ~sw (fun () ->
          let rec hear () =
            let keeper_name = Eio.Stream.take sent in
            said := Heard keeper_name :: !said;
            hear ()
          in
          hear ());
        let in_turn = Eio.Stream.create max_int in
        let told, tell = Eio.Promise.create () in
        (* Holds the Keeper's Owner slot with a preview of its own, which is
           what its announcement reads. *)
        let hold_a_turn keeper_name () =
          let turn () =
            let (_ : Keeper_turn_preview.writer) =
              Keeper_turn_preview.reset ~base_path ~keeper_name ~execution_scope:None
                ~turn_ref:None ~now:(Unix.gettimeofday ())
                ~redaction:Keeper_secret_redaction.empty
            in
            Eio.Stream.add in_turn ();
            Eio.Promise.await told
          in
          let owner =
            match Keeper_owner_registry.get ~base_path ~keeper_name with
            | Ok owner -> owner
            | Error err -> fail (Keeper_owner_registry.lookup_error_to_string err)
          in
          match Keeper_owner.run_maintenance_if_idle owner turn with
          | Ok (`Ran ()) -> ()
          | Ok (`Busy _) -> fail "the registered Owner should be idle"
          | Error err -> fail (Keeper_owner_error.error_to_string err)
        in
        let change_both_at_once () =
          List.iter (fun (_ : string) -> Eio.Stream.take in_turn) keeper_names;
          Eio.Time.sleep clock quiet_wait_s;
          said := [];
          List.iter
            (fun keeper_name -> Keeper_turn_preview_signal.changed ~base_path ~keeper_name)
            keeper_names;
          Eio.Time.sleep clock quiet_wait_s;
          Eio.Promise.resolve tell ()
        in
        Eio.Fiber.all (change_both_at_once :: List.map hold_a_turn keeper_names);
        match List.rev !said with
        | [ Sent first; Heard first_heard; Sent second; Heard second_heard ] ->
          check (list string) "each announcement is heard before the next" [ first; second ]
            [ first_heard; second_heard ];
          check (list string) "both Keepers are announced" keeper_names
            (List.sort String.compare [ first; second ])
        | said ->
          failf "the two announcements were: %s"
            (String.concat ", "
               (List.map
                  (function
                    | Sent name -> "sent " ^ name
                    | Heard name -> "heard " ^ name)
                  said))))
;;

(* A person's Keeper turn tells the account observer stream its progress at
   most once an interval. A change inside the interval waits for a later event
   of the turn, and the text it tells is the end of the answer. A turn that
   ends without a row tells that it failed at once. *)
let test_a_person_turn_tells_its_progress_once_an_interval () =
  Eio_main.run @@ fun _env ->
  let elapsed = ref 0.0 in
  let told = ref [] in
  let unsubscribe =
    Sse.subscribe_publication_inputs ~observer_instance_id:"person-turn-progress"
      (fun (event : Sse.external_event) ->
        match event.ext_payload with
        | `Assoc fields
          when List.assoc_opt "type" fields
               = Some (`String Server_preview_keeper_turn_progress.changed_event) ->
          told := fields :: !told
        | _ -> ())
  in
  Fun.protect ~finally:unsubscribe (fun () ->
    let engine_name =
      match Authz_types.Engine_name.of_string "kp-progress" with
      | Ok name -> name
      | Error err -> fail (Authz_id.error_to_string err)
    in
    let start () =
      Server_preview_keeper_turn_progress.start
        ~engine_name
        ~wall:(fun () -> 1_700_000_000.0)
        ~elapsed_s:(fun () -> !elapsed)
    in
    let progress = start () in
    let observe = Server_preview_keeper_turn_progress.observe progress in
    let delta ordinal text =
      Runtime_claude_stream_event.Text_delta
        { message_id = None; block = Assistant_block { uuid = "answer"; ordinal }; text }
    in
    let field fields name =
      match List.assoc_opt name fields with
      | Some (`String value) -> value
      | _ -> failf "the progress has no %s" name
    in
    let sent () =
      List.rev_map (fun fields -> field fields "activity", field fields "text_tail") !told
    in
    let interval = Server_turn_preview_broadcast.post_interval_s in
    let after seconds = elapsed := !elapsed +. seconds in
    observe Runtime_claude_stream_event.Conversation_compacted;
    check (list (pair string string)) "nothing before the turn starts" [] (sent ());
    observe (Runtime_claude_stream_event.Turn_started { turn_id = "turn"; model = "model" });
    check (list (pair string string)) "the start is told at once" [ "waiting", "" ] (sent ());
    after (interval /. 2.0);
    observe (delta 0 "Hello");
    check (list (pair string string)) "text inside the interval waits" [ "waiting", "" ] (sent ());
    after (interval /. 2.0);
    observe Runtime_claude_stream_event.Conversation_compacted;
    check (list (pair string string))
      "a later event of the turn tells it"
      [ "waiting", ""; "streaming", "Hello" ]
      (sent ());
    after interval;
    observe Runtime_claude_stream_event.Conversation_compacted;
    check int "a turn with nothing new tells nothing" 2 (List.length (sent ()));
    let long = String.concat "" (List.init Keeper_turn_preview.tail_bytes (fun _ -> "\234\176\128")) in
    observe (delta 1 long);
    (match sent () with
     | [ _; _; ("streaming", tail) ] ->
       check bool "the tail holds at most the preview's bytes" true
         (tail <> "" && String.length tail <= Keeper_turn_preview.tail_bytes);
       check bool "the tail is whole UTF-8" true (String.is_valid_utf_8 tail);
       check bool "the tail ends the answer" true (String.ends_with ~suffix:tail ("Hello" ^ long));
       Server_preview_keeper_turn_progress.failed progress;
       check (list (pair string string))
         "a turn that ends without a row tells it at once, inside the interval"
         [ "waiting", ""; "streaming", "Hello"; "streaming", tail; "failed", tail ]
         (sent ())
     | sent -> failf "the long text was told as %d progress events" (List.length sent));
    Server_preview_keeper_turn_progress.failed (start ());
    check int "a turn that told nothing tells no failure" 4 (List.length (sent ()));
    check bool "every progress names the Keeper's engine" true
      (List.for_all (fun fields -> field fields "name" = "kp-progress") !told))
;;

let () =
  run "turn_preview_announce"
    [ ( "preview"
      , [ test_case "only the shown writer reports" `Quick test_only_the_shown_writer_reports
        ; test_case "a burst is sent once after the interval" `Quick
            test_a_burst_is_sent_once_after_the_interval
        ; test_case "a reader has a turn between two Keepers" `Quick
            test_a_reader_has_a_turn_between_two_keepers
        ] )
    ; ( "person turn"
      , [ test_case "a person's turn tells its progress once an interval" `Quick
            test_a_person_turn_tells_its_progress_once_an_interval
        ] )
    ]
;;
