(** [keeper_artifact_read]'s [filter] from the request to the program and back.

    The program is found beside the running executable, so a stand-in is
    written there. What the real program does with a filter is tested in
    [tools/result-filter]. *)

open Alcotest
module F = Masc.Keeper_artifact_filter
module R = Masc.Keeper_artifact_read

let with_runtime f =
  Eio_main.run (fun env ->
    Process_eio.init
      ~cwd_default:(Eio.Stdenv.fs env)
      ~proc_mgr:(Eio.Stdenv.process_mgr env)
      ~clock:(Eio.Stdenv.clock env);
    Fun.protect ~finally:Process_eio.reset_for_testing f)
;;

let with_program script f =
  let path = Filename.concat (Filename.dirname Sys.executable_name) F.program_name in
  Out_channel.with_open_bin path (fun out ->
    output_string out ("#!/bin/sh\n" ^ script ^ "\n"));
  Unix.chmod path 0o755;
  Fun.protect ~finally:(fun () -> Sys.remove path) f
;;

let filter_stored content =
  let base_path = Filename.temp_dir "artifact-filter-run" "" in
  let stored : Tool_output.artifact_ref =
    Tool_blob_store.put_durable
      (Tool_blob_store.create ~base_path)
      ~bytes:content
      ~mime:"text/plain"
  in
  let execution =
    R.handle
      ~base_path
      ~args:
        (`Assoc
          [ "sha256", `String (Agent_core_sha256.to_hex stored.sha256)
          ; "filter", `String "length"
          ])
  in
  Yojson.Safe.from_string execution.raw_output
;;

let field name json = Yojson.Safe.Util.(to_string (member name json))

let test_the_program_gets_the_filter_and_the_whole_result () =
  with_runtime (fun () ->
    (* Four length bytes, the filter, and then the result. *)
    with_program
      {|[ "$1 $3 $5" = "--memory-bytes --fuel --answer-bytes" ] || exit 9
echo "answer json-lines"
exec /usr/bin/tail -c +5|}
      (fun () ->
         let json = filter_stored "[1]\n[2]\n" in
         check string "the answer" "length[1]\n[2]\n" (field "content" json);
         check string "how it was read" "json-lines" (field "read_as" json)))
;;

(* A caller that holds the text answers for its digest. The store has nothing
   under it, so a read that asked the store would fail. *)
let test_a_text_the_caller_holds_is_filtered () =
  with_runtime (fun () ->
    with_program {|echo "answer text"
exec /usr/bin/tail -c +5|} (fun () ->
      let sha256 = Agent_core_sha256.digest_string "kept by the caller" in
      let held asked =
        if Agent_core_sha256.equal asked sha256 then Some "kept by the caller" else None in
      let execution =
        R.handle_held
          ~held
          ~base_path:(Filename.temp_dir "artifact-filter-held" "")
          ~args:
            (`Assoc
              [ "sha256", `String (Agent_core_sha256.to_hex sha256)
              ; "filter", `String "length"
              ])
      in
      check string "the answer" "lengthkept by the caller"
        (field "content" (Yojson.Safe.from_string execution.raw_output))))
;;

let test_a_refusal_and_a_fault_are_told_apart () =
  with_runtime (fun () ->
    with_program "/bin/cat > /dev/null; echo 'refused failed'; printf 'cannot index'" (fun () ->
      check string "refused" "filter_failed" (field "error" (filter_stored "1")));
    with_program "/bin/cat > /dev/null; exit 3" (fun () ->
      check string "at fault" "filter_unavailable" (field "error" (filter_stored "1")));
    check string "not installed" "filter_unavailable" (field "error" (filter_stored "1")))
;;

let () =
  run
    "keeper_artifact_filter_run"
    [ ( "filter"
      , [ test_case "the program gets the filter and the whole result" `Quick
            test_the_program_gets_the_filter_and_the_whole_result
        ; test_case "a text the caller holds is filtered" `Quick
            test_a_text_the_caller_holds_is_filtered
        ; test_case "a refusal and a fault are told apart" `Quick
            test_a_refusal_and_a_fault_are_told_apart
        ] )
    ]
;;
