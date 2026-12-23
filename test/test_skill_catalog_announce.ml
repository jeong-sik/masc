(* RFC-0480 §3.4: the server tells the workspace's readers about a published
   skill catalog. That the service calls the server's observer on every
   publication, and only then, is test_skill_catalog_snapshot_service's
   "publication observer" case. *)

open Alcotest
open Masc

let test_a_publication_is_announced_once () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Unix.realpath (Filename.temp_dir "skill-catalog-announce-" "") in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    ignore (Workspace.init (Workspace.default_config base_path) ~agent_name:None);
    let heard = ref 0 in
    let id = "skill-catalog-announce" in
    Sse.subscribe_external ~may_read:(fun _ -> true) ~id
      ~callback:(fun (event : Sse.external_event) ->
        match Json_util.assoc_string_opt "type" event.ext_payload with
        | Some kind when String.equal kind Skill_catalog_published_event.event_type ->
          incr heard
        | Some _ | None -> ())
      ();
    Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () ->
      Server_skill_catalog_broadcast.announce ();
      check int "a publication announces once" 1 !heard))
;;

let () =
  run "skill_catalog_announce"
    [ ( "publication"
      , [ test_case "a publication is announced once" `Quick
            test_a_publication_is_announced_once ] )
    ]
;;
