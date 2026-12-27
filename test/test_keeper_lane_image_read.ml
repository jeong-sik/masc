(* [keeper_image_read] of a picture only a Lane store holds: the row that names
   it is checked, and the instance's read visibility decides who reads it. *)
open Alcotest
open Masc
module Store = Lane_addon_store
module Types = Lane_addon_types

let unwrap = function Ok value -> value | Error message -> fail message
let owner = "lane-owner"
let other = "lane-other"

let png red = unwrap (Rgb_png.encode ~width:1 ~height:1 ~rgb:(String.make 1 (Char.chr red) ^ "\000\000"))

let row ~instance_id seq evidence : Types.row =
  { id = Printf.sprintf "%s/%d/screen" instance_id seq
  ; lane_id = instance_id ^ "/screen"
  ; kind = Types.Value
  ; title = "screen"
  ; observed_at = float_of_int seq
  ; subject_id = "machine"
  ; clock = None
  ; actor = None
  ; fields = []
  ; evidence
  ; related_ids = []
  }
;;

(* One detached-process record with one picture per observation, as a commit
   leaves it: no worker runs, so only the retained files answer. *)
let retain store ~instance_id ~visibility pictures =
  let references =
    List.mapi
      (fun index bytes ->
         let seq = index + 1 in
         let reference = unwrap (Store.write_png_blob store bytes) in
         Store.append_observation store ~instance_id ~seq ~sources:(`List [])
           { rows = [ row ~instance_id seq [ reference ] ]; coverage = [] }
         |> Result.map_error Store.observation_write_error_to_string
         |> unwrap;
         reference.Types.uri)
      pictures
  in
  unwrap
    (Store.save_binding store ~instance_id
       (`Assoc
          [ "instance_id", `String instance_id
          ; "run_id", `String "run"
          ; "observation_seq", `Int (List.length pictures)
          ; "visibility", visibility
          ; "source_access", Lane_addon_sources.access_to_json Lane_addon_sources.Unauthenticated
          ; "configuration", `Null
          ; "binding", `Assoc [ "sources", `List [] ]
          ; "lifecycle", Lane_addon_lifecycle.state_to_json Lane_addon_lifecycle.Attached
          ; "execution_authority", `Null
          ; "resource", `Null
          ; "package", `Assoc [ "resources", `Assoc [ "max_reply_bytes", `Int 65536 ] ]
          ]));
  references
;;

let shared = `Assoc [ "kind", `String "shared" ]
let operator_only = `Assoc [ "kind", `String "operator" ]
let keeper_only keeper = `Assoc [ "kind", `String "keeper"; "keeper", `String keeper ]

let with_lanes f =
  Eio_main.run @@ fun env ->
  Masc_test_deps.with_scratch_workspace ~fs:(Eio.Stdenv.fs env) @@ fun config ->
  let store = Store.of_config config in
  let base_path = config.Workspace.base_path in
  f ~base_path ~config ~store
;;

let read ~config keeper args =
  let meta =
    unwrap (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper ]))
  in
  Keeper_image_read.handle ~config ~meta ~args:(`Assoc args) ()
;;

let lane ~instance_id ~seq uri =
  [ "instance_id", `String instance_id; "seq", `Int seq; "evidence_uri", `String uri ]
;;

let field name (result : Keeper_tool_execution.t) =
  match result.data with
  | Some data -> Yojson.Safe.Util.member name data
  | None -> fail "the result carries no typed data"
;;

let reads label expected (result : Keeper_tool_execution.t) =
  match result.content_blocks with
  | Some
      [ Llm_provider.Types.Text _
      ; Llm_provider.Types.Image { media_type = "image/png"; source = Base64 data }
      ] ->
    check bool label true (String.equal (Base64.decode_exn data) expected)
  | Some _ | None -> failf "%s: no pixels: %s" label result.raw_output
;;

let refuses label code (result : Keeper_tool_execution.t) =
  check bool (label ^ ": no pixels") true (Option.is_none result.content_blocks);
  check string label code (Yojson.Safe.Util.to_string (field "error" result))
;;

let under store parts = List.fold_left Filename.concat (Store.root store) parts
let binding_file store ~instance_id = under store [ Store.binding_path instance_id ]

let observation_file store ~instance_id seq =
  under store [ "observations"; Agent_core_sha256.hex instance_id; Printf.sprintf "%020d.json" seq ]
;;

let overwrite path bytes =
  Unix.chmod path 0o600;
  Out_channel.with_open_bin path (fun channel -> output_string channel bytes)
;;

let sha256_of_uri uri = String.sub uri (String.length "lane-png:") 64

let test_reads_past_and_latest_observations () =
  with_lanes @@ fun ~base_path ~config ~store ->
  let instance_id = "shared-lane" in
  let first, second = png 10, png 20 in
  let uris = retain store ~instance_id ~visibility:shared [ first; second ] in
  let first_uri, second_uri = List.nth uris 0, List.nth uris 1 in
  let sha256 = sha256_of_uri first_uri in
  let attachments = Attachment_store.create ~base_path in
  check bool "no attachment holds the picture" true
    (Attachment_store.get_bytes_by_sha256 attachments
       ~sha256:(Agent_core_sha256.digest_string first)
     = Ok None);
  let by_hash = read ~config owner [ "artifact", `String sha256 ] in
  refuses "its hash alone opens nothing" "artifact_not_found" by_hash;
  check bool "the refusal names the arguments that read it" true
    (String_util.contains_substring
       (Yojson.Safe.Util.to_string (field "detail" by_hash))
       "evidence_uri");
  refuses "a lane URI is no artifact handle" "invalid_artifact"
    (read ~config owner [ "artifact", `String first_uri ]);
  let past = read ~config owner (lane ~instance_id ~seq:1 first_uri) in
  reads "a past observation" first past;
  check int "the result names its observation" 1 (Yojson.Safe.Util.to_int (field "seq" past));
  check (list string) "the call hands over the attachment it stored"
    [ sha256 ] (List.map Agent_core_sha256.to_hex past.made_attachments);
  reads "the latest observation" second (read ~config owner (lane ~instance_id ~seq:2 second_uri))
;;

let test_the_row_must_name_the_picture () =
  with_lanes @@ fun ~base_path:_ ~config ~store ->
  let instance_id = "shared-lane" in
  let uris = retain store ~instance_id ~visibility:shared [ png 10; png 20 ] in
  let unlisted = unwrap (Store.write_png_blob store (png 30)) in
  let hidden =
    List.hd (retain store ~instance_id:"hidden-lane" ~visibility:(keeper_only other) [ png 40 ])
  in
  let refused label seq uri =
    refuses label "lane_image_not_in_observation" (read ~config owner (lane ~instance_id ~seq uri))
  in
  refused "a picture of another observation" 1 (List.nth uris 1);
  refused "a stored picture no row names" 1 unlisted.uri;
  refused "a picture of a hidden instance named through a shared one" 1 hidden;
  refuses "an observation past the committed one" "lane_observation_not_found"
    (read ~config owner (lane ~instance_id ~seq:3 (List.hd uris)))
;;

let test_visibility_decides_the_reader () =
  with_lanes @@ fun ~base_path:_ ~config ~store ->
  let bytes = png 10 in
  let instance_id = "owned-lane" in
  let uri = List.hd (retain store ~instance_id ~visibility:(keeper_only owner) [ bytes ]) in
  let operator_uri =
    List.hd (retain store ~instance_id:"operator-lane" ~visibility:operator_only [ png 20 ])
  in
  let stranger = read ~config other (lane ~instance_id ~seq:1 uri) in
  refuses "another Keeper's lane" "lane_instance_unavailable" stranger;
  refuses "an operator lane" "lane_instance_unavailable"
    (read ~config owner (lane ~instance_id:"operator-lane" ~seq:1 operator_uri));
  let absent = read ~config other (lane ~instance_id:"absent-lane" ~seq:1 uri) in
  check string "a hidden instance answers as an absent one" absent.raw_output stranger.raw_output;
  reads "the owner's lane" bytes (read ~config owner (lane ~instance_id ~seq:1 uri));
  overwrite (binding_file store ~instance_id) "damaged";
  let unreadable = read ~config owner (lane ~instance_id ~seq:1 uri) in
  refuses "an instance whose record is damaged" "lane_instance_unavailable" unreadable;
  check string "an unreadable record answers as an absent one" absent.raw_output
    unreadable.raw_output
;;

let test_accounts_sharing_a_server () =
  with_lanes @@ fun ~base_path ~config ~store ->
  let person = "lane-person" in
  let owned, persons = png 10, png 20 in
  let instance_id = "owned-lane" and persons_lane = "person-lane" in
  let uri = List.hd (retain store ~instance_id ~visibility:(keeper_only owner) [ owned ]) in
  let persons_uri =
    List.hd (retain store ~instance_id:persons_lane ~visibility:(keeper_only person) [ persons ])
  in
  Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ owner; other ] @@ fun fx ->
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"lane-person-id" ~engine_name:person;
  refuses "another Keeper of the same operator" "lane_instance_unavailable"
    (read ~config other (lane ~instance_id ~seq:1 uri));
  refuses "a person's Keeper reads no operator Keeper's lane" "lane_instance_unavailable"
    (read ~config person (lane ~instance_id ~seq:1 uri));
  refuses "an operator's Keeper reads no person's lane" "lane_instance_unavailable"
    (read ~config owner (lane ~instance_id:persons_lane ~seq:1 persons_uri));
  let unresolved =
    Lane_addon_snapshot.read_retained_image ~keeper_caller:Keeper_access.Unresolved_turn
      ~config ~access:(Lane_addon_sources.Keeper owner) ~instance_id
      ~seq:1 ~max_bytes:65536
      (Option.get (Store.png_blob_reference_of_uri uri))
  in
  check bool "a turn whose Keeper was not resolved reads nothing" true
    (unresolved = Error Lane_addon_snapshot.Image_instance_unavailable);
  reads "an operator Keeper's own lane" owned (read ~config owner (lane ~instance_id ~seq:1 uri));
  reads "a person's Keeper's own lane" persons
    (read ~config person (lane ~instance_id:persons_lane ~seq:1 persons_uri))
;;

let test_missing_damaged_and_oversized_files () =
  with_lanes @@ fun ~base_path:_ ~config ~store ->
  let instance_id = "shared-lane" in
  let uris = retain store ~instance_id ~visibility:shared [ png 10; png 20; png 30 ] in
  let uri seq = List.nth uris (seq - 1) in
  let file seq =
    let hash = sha256_of_uri (uri seq) in
    under store [ "evidence"; String.sub hash 0 2; hash ^ ".png" ]
  in
  let attempt seq = read ~config owner (lane ~instance_id ~seq (uri seq)) in
  Sys.remove (file 1);
  refuses "a file the store lost" "lane_image_missing" (attempt 1);
  overwrite (file 2) "damaged";
  refuses "a file whose bytes changed" "lane_image_read_failed" (attempt 2);
  let previous = Sys.getenv_opt "MASC_KEEPER_VISION_MAX_IMAGE_BYTES" in
  Unix.putenv "MASC_KEEPER_VISION_MAX_IMAGE_BYTES" "32";
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "MASC_KEEPER_VISION_MAX_IMAGE_BYTES" (Option.value previous ~default:""))
    (fun () -> refuses "a file over the image limit" "image_too_large" (attempt 3));
  Sys.remove (observation_file store ~instance_id 3);
  let lost = attempt 3 in
  refuses "an observation file the store lost" "lane_image_read_failed" lost;
  check string "the refusal names no server path" "a retained observation is unreadable"
    (Yojson.Safe.Util.to_string (field "detail" lost))
;;

let test_arguments_come_together () =
  with_lanes @@ fun ~base_path:_ ~config ~store ->
  let instance_id = "shared-lane" in
  let uri = List.hd (retain store ~instance_id ~visibility:shared [ png 10 ]) in
  let whole = lane ~instance_id ~seq:1 uri in
  let refused label args = refuses label "invalid_args" (read ~config owner args) in
  List.iter (fun (name, _) -> refused ("without " ^ name) (List.remove_assoc name whole)) whole;
  refused "beside a path" (("path", `String "a.png") :: whole);
  refused "beside an artifact" (("artifact", `String (sha256_of_uri uri)) :: whole);
  refused "a repeated argument" (("seq", `Int 1) :: whole);
  refused "observation zero" (lane ~instance_id ~seq:0 uri);
  refused "a blank instance" (lane ~instance_id:" " ~seq:1 uri);
  List.iter
    (fun scheme -> refused scheme (lane ~instance_id ~seq:1 (scheme ^ sha256_of_uri uri)))
    [ "lane-evidence:"; "lane-sequence:"; "lane-wav:"; "" ];
  check (option string) "a path beside lane arguments reads no sandbox file" None
    (Keeper_image_source.sandbox_path (`Assoc (("path", `String "a.png") :: whole)))
;;

let () =
  run "Keeper lane image read"
    [ ( "retained picture"
      , [ test_case "past and latest observations" `Quick test_reads_past_and_latest_observations
        ; test_case "only a picture its row names" `Quick test_the_row_must_name_the_picture
        ; test_case "visibility decides the reader" `Quick test_visibility_decides_the_reader
        ; test_case "accounts sharing a server" `Quick test_accounts_sharing_a_server
        ; test_case "missing, damaged and oversized files" `Quick
            test_missing_damaged_and_oversized_files
        ; test_case "arguments come together" `Quick test_arguments_come_together
        ] )
    ]
;;
