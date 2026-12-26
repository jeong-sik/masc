(* Keeper_surface_post target resolution + assistant-only
   store append.

   resolve_target is pure (surface label + channel arg + bindings in,
   target or error out). The Discord transport path needs a live REST
   client and stays operational; the dashboard persistence path is
   covered against a temp store here. *)

let () =
  Alcotest.run "keeper_surface_post"
    (List.concat
       [ Test_keeper_surface_post_target.suites
       ; Test_keeper_surface_post_mentions.suites
       ; Test_keeper_surface_post_args.suites
       ; Test_keeper_surface_post_files.suites
       ; Test_keeper_surface_post_replay.suites
       ; Test_keeper_surface_post_conversation.suites
       ])
