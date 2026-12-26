exception Observer_failed
exception Cancel_waiter

let key = "test.recovery"
let other_key = "test.recovery_other"

let write_file path contents =
  let channel = open_out path in
  Fun.protect ~finally:(fun () -> close_out channel)
    (fun () -> output_string channel contents)

let read ?(key = key) () = Option.get (Prompt_registry.find_prompt key)

let write_over ~base_path (prompt : Prompt_registry.listed_prompt) value =
  Prompt_registry.write_override ~base_path ~revision:prompt.revision prompt.key
    value

let written = function
  | Ok Prompt_registry.Written -> true
  | Ok Prompt_registry.Moved -> false
  | Error
      ( Prompt_registry.Validation_error detail
      | Prompt_registry.Persistence_error detail ) ->
      Alcotest.fail detail

let with_registry f =
  Eio_main.run @@ fun _env ->
  Eio_guard.enable ();
  let base_path = Filename.temp_file "prompt-recovery-" "" in
  Sys.remove base_path;
  Unix.mkdir base_path 0o700;
  let prompts = Filename.concat base_path "prompts" in
  Unix.mkdir prompts 0o700;
  let masc_dir = Filename.concat base_path ".masc" in
  Unix.mkdir masc_dir 0o700;
  List.iter
    (fun key ->
      write_file (Filename.concat prompts (key ^ ".md"))
        "---\ndescription: recovery fixture\ncategory: test\n---\nfile body")
    [ key; other_key ];
  Fun.protect
    ~finally:(fun () ->
      Prompt_registry.set_restore_failure_observer (fun () -> ());
      Prompt_registry.clear ();
      Eio_guard.disable ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      Prompt_registry.clear ();
      Prompt_registry.set_markdown_dir prompts;
      f ~base_path ~path:(Filename.concat masc_dir "prompt_overrides.json"))

let set_persisted ?key base_path text =
  Alcotest.(check bool) "nobody else wrote this prompt" true
    (written (write_over ~base_path (read ?key ()) (Some text)))

let test_observer_failure_keeps_committed_restore_and_allows_next_write () =
  with_registry @@ fun ~base_path ~path ->
  set_persisted base_path "stale override";
  write_file path "{";
  let failure = Observer_failed in
  Prompt_registry.set_restore_failure_observer (fun () -> raise failure);
  (match Prompt_registry.restore_overrides base_path with
   | () -> Alcotest.fail "observer failure disappeared"
   | exception exn ->
       Alcotest.(check bool) "original observer exception" true (exn == failure));
  Alcotest.(check string) "rejected restore already committed fallback"
    "file body" (Prompt_registry.get_prompt key);
  Prompt_registry.set_restore_failure_observer (fun () -> ());
  Sys.remove path;
  set_persisted base_path "repaired override";
  Prompt_registry.clear_prompt_override key;
  Prompt_registry.restore_overrides base_path;
  Alcotest.(check string) "next persisted mutation survives reload"
    "repaired override" (Prompt_registry.get_prompt key);
  (match Prompt_registry.clear_prompt_override_persisted ~base_path key with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  Prompt_registry.restore_overrides base_path;
  Alcotest.(check string) "persisted clear remains usable"
    "file body" (Prompt_registry.get_prompt key)

let test_observer_can_persist_a_followup () =
  with_registry @@ fun ~base_path ~path ->
  write_file path "{";
  let observed_fallback = ref false in
  Prompt_registry.set_restore_failure_observer (fun () ->
    observed_fallback := String.equal "file body" (Prompt_registry.get_prompt key);
    Sys.remove path;
    set_persisted base_path "observer repair");
  Prompt_registry.restore_overrides base_path;
  Alcotest.(check bool) "observer sees committed fallback" true !observed_fallback;
  Alcotest.(check string) "observer mutation remains live"
    "observer repair" (Prompt_registry.get_prompt key);
  Prompt_registry.set_restore_failure_observer (fun () -> ());
  Prompt_registry.clear_prompt_override key;
  Prompt_registry.restore_overrides base_path;
  Alcotest.(check string) "observer repair is durable"
    "observer repair" (Prompt_registry.get_prompt key)

let test_coordination_exceptions_keep_identity_backtrace_and_reusability () =
  with_registry @@ fun ~base_path:_ ~path:_ ->
  let store = Prompt_registry_store.default () in
  let locked f = Prompt_registry_store.with_override_mutation_lock store f in
  List.iter
    (fun failure ->
      let original_backtrace = ref "" in
      (match locked (fun () ->
         try raise failure with exn ->
           let backtrace = Printexc.get_raw_backtrace () in
           original_backtrace := Printexc.raw_backtrace_to_string backtrace;
           Printexc.raise_with_backtrace exn backtrace) with
       | () -> Alcotest.fail "coordination exception disappeared"
       | exception exn ->
           let backtrace = Printexc.get_raw_backtrace () in
           Alcotest.(check bool) "original exception identity" true (exn == failure);
           (* Re-raise adds propagation frames; the original throwing frames
              remain the prefix rather than being replaced by the unlock site. *)
           let observed = Printexc.raw_backtrace_to_string backtrace in
           Alcotest.(check bool) "throwing frames were captured" true
             (String.length !original_backtrace > 0);
           Alcotest.(check bool) "original throwing frames retained" true
             (String.starts_with ~prefix:!original_backtrace observed));
      Alcotest.(check int) "coordination lock remains usable" 42
        (locked (fun () -> 42)))
    [ Failure "callback failure"; Eio.Cancel.Cancelled Cancel_waiter ]

let test_waiting_mutation_is_cancellable () =
  with_registry @@ fun ~base_path:_ ~path:_ ->
  let store = Prompt_registry_store.default () in
  let locked f = Prompt_registry_store.with_override_mutation_lock store f in
  Eio.Switch.run @@ fun sw ->
  let held, signal_held = Eio.Promise.create () in
  let release, signal_release = Eio.Promise.create () in
  let owner_done, signal_owner_done = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    locked (fun () ->
      Eio.Promise.resolve signal_held ();
      Eio.Promise.await release);
    Eio.Promise.resolve signal_owner_done ());
  Eio.Promise.await held;
  let context, signal_context = Eio.Promise.create () in
  let cancelled, signal_cancelled = Eio.Promise.create () in
  let entered = ref false in
  Eio.Fiber.fork ~sw (fun () ->
    let was_cancelled =
      try
        Eio.Cancel.sub (fun cancellation ->
          Eio.Promise.resolve signal_context cancellation;
          locked (fun () -> entered := true));
        false
      with Eio.Cancel.Cancelled _ -> true
    in
    Eio.Promise.resolve signal_cancelled was_cancelled);
  Eio.Cancel.cancel (Eio.Promise.await context) Cancel_waiter;
  let was_cancelled = Eio.Promise.await cancelled in
  Eio.Promise.resolve signal_release ();
  Eio.Promise.await owner_done;
  Alcotest.(check bool) "waiting cancellation propagated" true was_cancelled;
  Alcotest.(check bool) "cancelled mutation never entered" false !entered;
  Alcotest.(check int) "subsequent mutation enters" 7 (locked (fun () -> 7))

let test_import_does_not_overwrite_a_later_edit () =
  with_registry @@ fun ~base_path ~path:_ ->
  let apply expected =
    match Prompt_registry.set_override_persisted_if_current ~base_path ~expected key "imported" with
    | Ok changed -> changed
    | Error (Validation_error detail | Persistence_error detail) -> Alcotest.fail detail
  in
  set_persisted base_path "previewed";
  set_persisted base_path "edited by another operator";
  Alcotest.(check bool) "stale import conflicts" false (apply (Some "previewed"));
  Prompt_registry.restore_overrides base_path;
  Alcotest.(check string) "the intervening edit is durable" "edited by another operator"
    (Prompt_registry.get_prompt key);
  Alcotest.(check bool) "matching import commits" true (apply (Some "edited by another operator"))

let saved_on_disk path =
  match Prompt_override_persistence.load ~path with
  | Error error -> Alcotest.fail (Prompt_override_persistence.error_to_string error)
  | Ok entries ->
      List.map
        (fun (entry : Prompt_override_persistence.entry) -> entry.key, entry.value)
        entries

(* Two operators have the same prompt open. What the second one sends was
   written over texts that are no longer there. *)
let test_a_write_replaces_only_what_was_read () =
  with_registry @@ fun ~base_path ~path ->
  let first = read () and second = read () in
  let write prompt value = written (write_over ~base_path prompt value) in
  Alcotest.(check bool) "the first save is applied" true
    (write first (Some "from the first"));
  Alcotest.(check bool) "the second is not" false
    (write second (Some "from the second"));
  Alcotest.(check string) "the first text is in force" "from the first"
    (Prompt_registry.get_prompt key);
  Alcotest.(check (list (pair string string))) "and in the file"
    [ key, "from the first" ] (saved_on_disk path);
  Alcotest.(check bool) "nor does an old read drop it" false (write second None);
  Alcotest.(check bool) "another prompt is not held up by it" true
    (write (read ~key:other_key ()) (Some "on its own"));
  let seen = read () in
  Alcotest.(check bool) "the second operator reads it and saves over it" true
    (write seen (Some "from the second"));
  Alcotest.(check bool) "what was read before that no longer drops it" false
    (write seen None);
  Alcotest.(check bool) "what is read now does" true (write (read ()) None);
  Alcotest.(check string) "and the default is back" "file body"
    (Prompt_registry.get_prompt key);
  Alcotest.(check bool) "a read from before the first save names the same texts again"
    true (String.equal first.revision (read ()).revision)

(* The operator wrote over the default they saw. Another release's default is
   a text they have not seen, though nobody saved anything. *)
let test_a_write_over_a_changed_default_is_not_applied () =
  with_registry @@ fun ~base_path ~path:_ ->
  let before = read () in
  let prompts = Option.get (Prompt_registry.get_markdown_dir ()) in
  write_file (Filename.concat prompts (key ^ ".md"))
    "---\ndescription: recovery fixture\ncategory: test\n---\nthe next default";
  Prompt_registry.set_markdown_dir prompts;
  Alcotest.(check bool) "the save is not applied" false
    (written (write_over ~base_path before (Some "written over the old default")));
  Alcotest.(check string) "the new default is in force" "the next default"
    (Prompt_registry.get_prompt key);
  Alcotest.(check bool) "after reading it, the save is applied" true
    (written (write_over ~base_path (read ()) (Some "written over the new default")))

(* The boot meets a file it cannot read and runs on the prompt files. What is
   in that file is still the operator's, so nothing may be saved over it; once
   it reads again, a save keeps the prompts this process never loaded. *)
let test_an_unreadable_file_is_not_written_over () =
  with_registry @@ fun ~base_path ~path ->
  let on_disk () = In_channel.with_open_bin path In_channel.input_all in
  set_persisted base_path "first override";
  let preset_entry = List.hd (Prompt_registry.override_entries ()) in
  set_persisted ~key:other_key base_path "second override";
  let readable = on_disk () in
  let unreadable = "{" ^ readable in
  write_file path unreadable;
  Prompt_registry.restore_overrides base_path;
  let refused label = function
    | Ok () -> Alcotest.failf "%s: saved over an unreadable file" label
    | Error (Prompt_registry.Validation_error detail) -> Alcotest.failf "%s: %s" label detail
    | Error (Prompt_registry.Persistence_error _) ->
        Alcotest.(check string) (label ^ ": the file is as it was") unreadable (on_disk ())
  in
  refused "set"
    (write_over ~base_path (read ()) (Some "third override")
     |> Result.map (fun (_ : Prompt_registry.override_write) -> ()));
  refused "set if current"
    (Prompt_registry.set_override_persisted_if_current ~base_path ~expected:None key
       "third override"
     |> Result.map (fun (_ : bool) -> ()));
  refused "preset entry" (Prompt_registry.restore_persisted_entry ~base_path preset_entry);
  refused "clear"
    (Prompt_registry.clear_prompt_override_persisted ~base_path key
     |> Result.map_error (fun detail -> Prompt_registry.Persistence_error detail));
  let check_saved label expected =
    Alcotest.(check (list (pair string string))) label expected (saved_on_disk path)
  in
  write_file path readable;
  set_persisted base_path "third override";
  check_saved "the other saved prompt is kept"
    [ key, "third override"; other_key, "second override" ];
  (* A damaged file can also be moved aside while the server runs. *)
  Prompt_registry.restore_overrides base_path;
  Sys.remove path;
  set_persisted base_path "fourth override";
  check_saved "without the file, a save writes all that is in force"
    [ key, "fourth override"; other_key, "second override" ];
  (* An import reads the file, so without one it expects no saved text. *)
  Sys.remove path;
  let import expected =
    match
      Prompt_registry.set_override_persisted_if_current ~base_path ~expected key "imported"
    with
    | Ok written -> written
    | Error (Validation_error detail | Persistence_error detail) -> Alcotest.fail detail
  in
  Alcotest.(check bool) "without the file, text only this process holds is no match" false
    (import (Some "fourth override"));
  Alcotest.(check bool) "without the file, the import is saved" true (import None);
  check_saved "the import keeps the other prompt in force"
    [ key, "imported"; other_key, "second override" ]

let () =
  Printexc.record_backtrace true;
  Alcotest.run "prompt-mutation-recovery"
    [ "recovery",
      [ Alcotest.test_case "a write replaces only what was read" `Quick
          test_a_write_replaces_only_what_was_read
      ; Alcotest.test_case "a write over a changed default is not applied" `Quick
          test_a_write_over_a_changed_default_is_not_applied
      ; Alcotest.test_case "import compares the saved text" `Quick
          test_import_does_not_overwrite_a_later_edit
      ; Alcotest.test_case "an unreadable file is not written over" `Quick
          test_an_unreadable_file_is_not_written_over
      ; Alcotest.test_case "raising observer preserves commit and future writes"
          `Quick test_observer_failure_keeps_committed_restore_and_allows_next_write
      ; Alcotest.test_case "observer can persist a followup" `Quick
          test_observer_can_persist_a_followup
      ; Alcotest.test_case "coordination exceptions preserve provenance" `Quick
          test_coordination_exceptions_keep_identity_backtrace_and_reusability
      ; Alcotest.test_case "waiting mutation cancellation" `Quick
          test_waiting_mutation_is_cancellable
      ] ]
