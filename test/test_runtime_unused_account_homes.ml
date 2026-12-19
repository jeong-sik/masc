(* The operator's account homes no provider declares: listed newest first,
   left out when a provider names them as spelled or through a link, and
   removed with what is in them. *)

open Alcotest
module H = Runtime_unused_account_homes
module L = Runtime_account_home_layout

let runtime_root () = Unix.realpath (Filename.temp_dir "unused-account-homes" "")

let make_home ~runtime_root client account_id ~mtime =
  match Runtime_account_home_folder.make ~runtime_root ~account_id ~client with
  | Ok home ->
    Unix.utimes home mtime mtime;
    home
  | Error detail -> failf "the home %s was not made: %s" account_id detail

let named (entries : H.entry list) =
  List.map (fun (entry : H.entry) -> H.client_to_string entry.client ^ "/" ^ entry.account_id) entries

(* Four homes, two of them declared: one as spelled, one through a link.
   Beside them, what a login never makes: a directory another user may read
   and a file. *)
let fixture () =
  let runtime_root = runtime_root () in
  let declared = make_home ~runtime_root L.Codex_home "declared" ~mtime:1000. in
  let unused = make_home ~runtime_root L.Codex_home "unused" ~mtime:2000. in
  let linked = make_home ~runtime_root L.Claude_home "linked" ~mtime:3000. in
  let newest = make_home ~runtime_root L.Claude_home "newest" ~mtime:4000. in
  let link = Filename.concat runtime_root "claude-link" in
  Unix.symlink linked link;
  let codex_dir = Filename.dirname unused in
  Unix.mkdir (Filename.concat codex_dir "shared") 0o755;
  close_out (open_out (Filename.concat codex_dir "stray"));
  runtime_root, [ declared; link; "/nowhere/home" ], unused, newest

let test_the_homes_no_provider_declares_are_listed () =
  let runtime_root, declared, _, _ = fixture () in
  match H.list ~runtime_root ~declared with
  | Error detail -> failf "the homes were not listed: %s" detail
  | Ok entries ->
    check (list string) "newest first, without the declared ones"
      [ "claude/newest"; "codex/unused" ] (named entries)

let test_a_runtime_root_with_no_homes_lists_none () =
  match H.list ~runtime_root:(runtime_root ()) ~declared:[] with
  | Error detail -> failf "the homes were not listed: %s" detail
  | Ok entries -> check (list string) "no homes" [] (named entries)

let refusal = function
  | Ok (_ : string) -> "unused"
  | Error H.Not_a_home -> "not a home"
  | Error H.Declared -> "declared"
  | Error (H.Unreadable _) -> "unreadable"

let test_only_an_unused_home_is_named () =
  let runtime_root, declared, unused, _ = fixture () in
  let unused_home client account_id = refusal (H.unused_home ~runtime_root ~declared client ~account_id) in
  check string "an unused home" "unused" (unused_home L.Codex_home "unused");
  check string "the home of the id" unused
    (match H.unused_home ~runtime_root ~declared L.Codex_home ~account_id:"unused" with
     | Ok home -> home
     | Error _ -> fail "the unused home was refused");
  check string "a declared home" "declared" (unused_home L.Codex_home "declared");
  check string "a home declared through a link" "declared" (unused_home L.Claude_home "linked");
  check string "an id of the other client" "not a home" (unused_home L.Claude_home "unused");
  check string "a directory another user may read" "not a home" (unused_home L.Codex_home "shared");
  check string "a file" "not a home" (unused_home L.Codex_home "stray");
  check string "a path" "not a home" (unused_home L.Codex_home "../codex/unused");
  check string "a NUL" "not a home" (unused_home L.Codex_home "unused\000");
  check string "no such id" "not a home" (unused_home L.Codex_home "missing")

(* A client folder that is a link is no folder a login makes: what it points
   at is outside the runtime root, so nothing there is listed or named. *)
let test_a_home_under_a_linked_client_folder_is_none () =
  let runtime_root = runtime_root () in
  let elsewhere = Unix.realpath (Filename.temp_dir "unused-account-elsewhere" "") in
  let victim = Filename.concat elsewhere "victim" in
  Unix.mkdir victim 0o700;
  let clients = Filename.concat runtime_root L.clients_dir in
  Unix.mkdir clients 0o700;
  Unix.symlink elsewhere (Filename.concat clients (L.client_dir L.Codex_home));
  (match H.list ~runtime_root ~declared:[] with
   | Error detail -> failf "the homes were not listed: %s" detail
   | Ok entries -> check (list string) "nothing is listed" [] (named entries));
  check string "the folder it points into" "not a home"
    (refusal (H.unused_home ~runtime_root ~declared:[] L.Codex_home ~account_id:"victim"));
  check bool "stays" true (Sys.file_exists victim)

let test_a_removed_home_is_gone () =
  let runtime_root, declared, unused, newest = fixture () in
  close_out (open_out (Filename.concat unused "auth.json"));
  Unix.symlink newest (Filename.concat unused "other-home");
  (match H.remove unused with
   | Ok () -> ()
   | Error detail -> failf "the home was not removed: %s" detail);
  check bool "the home is gone" false (Sys.file_exists unused);
  check bool "the home a link in it pointed at stays" true (Sys.file_exists newest);
  match H.list ~runtime_root ~declared with
  | Error detail -> failf "the homes were not listed: %s" detail
  | Ok entries -> check (list string) "it is listed no more" [ "claude/newest" ] (named entries)

let () =
  run "runtime_unused_account_homes"
    [ ( "homes"
      , [ test_case "the homes no provider declares are listed" `Quick
            test_the_homes_no_provider_declares_are_listed
        ; test_case "a runtime root with no homes lists none" `Quick
            test_a_runtime_root_with_no_homes_lists_none
        ; test_case "only an unused home is named" `Quick test_only_an_unused_home_is_named
        ; test_case "a home under a linked client folder is none" `Quick
            test_a_home_under_a_linked_client_folder_is_none
        ; test_case "a removed home is gone" `Quick test_a_removed_home_is_gone
        ] )
    ]
