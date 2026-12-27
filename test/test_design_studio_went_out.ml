(* masc.design_studio_worker, what went out, as Keepers read it: its story is
   open to all of them, and a file of it comes as it is. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called

let files = Alcotest.(check (list (pair string string)))

let guide = "# slow-bread\n\n천천히 구운 빵"
let font = "wOF2\000\001\255"
let long = String.concat "\n" (List.init 900 (fun n -> Printf.sprintf "<p>%d번째 줄</p>" n))
let tar =
  packed "slow-bread" ~story:[ "Made for a proof." ]
    [ "DESIGN.md", guide; "fonts/bread.woff2", font; "page.html", long ]

(* slow-bread@1.0.0, made of the first draft. *)
let goes_out ?(tar = tar) run =
  let { Kit.store; names; kept; _ } = run.kit in
  let draft = List.find (fun (draft : Drafts.t) -> draft.n = 1) (drafts run) in
  let bytes = String.length tar and tar = ok (Bytes.put kept tar) in
  match ok (Store.read store (fun db -> Releases.next db names kept draft ~print:None)) with
  | Releases.There_already _ -> Alcotest.fail "nothing went out before"
  | Goes_out plan ->
    (match ok (Releases.keep store names kept draft plan ~tar ~bytes ~note:"" ~who:"bakery" ~now:1.) with
     | Some _ -> ()
     | None -> Alcotest.fail "nobody came in between")

let release = string "slow-bread@1.0.0"
let read ?keeper run more = does ?keeper run "design_read" more

let every_keeper_reads_it ~sw folder =
  let run = two_drafts ~sw folder in
  goes_out run;
  let tells arguments = has (read run ~keeper:"sign-painter" arguments).text in
  let design = "of", string "slow-bread" and releases = "what", string "releases" in
  List.iter (fun arguments -> tells arguments "slow-bread@1.0.0, made of slow-bread/1")
    [ []; [ releases ]; [ design ]; [ design; releases ] ];
  let story = [ "of", release ] in
  tells story "Made for a proof."; tells story "tokens.json, frozen: ink. it stands alone";
  tells story (Printf.sprintf "fonts/bread.woff2 %d" (String.length font))

let a_file_comes_as_it_is ~sw folder =
  let run = two_drafts ~sw folder in
  goes_out run;
  let file name = read run [ "of", release; "file", string name ] in
  has (file "DESIGN.md").text guide;
  files "a text is only shown" [] (file "DESIGN.md").files;
  files "anything else is a file" [ "file:///slow-bread@1.0.0/fonts/bread.woff2", font ] (file "fonts/bread.woff2").files;
  files "a long text, too" [ "file:///slow-bread@1.0.0/page.html", long ] (file "page.html").files;
  files "and all of it" [ "file:///slow-bread-1.0.0.tar", tar ] (file "slow-bread-1.0.0.tar").files;
  let small = start ~sw folder ~max_reply_bytes:4_000 in
  let without_room = read small [ "of", release; "file", string "slow-bread-1.0.0.tar" ] in
  files "one that finds no room" [] without_room.files;
  has without_room.text "design_read {\"of\":\"slow-bread@1.0.0\",\"file\":\"DESIGN.md\"}"

(* The host would answer that it was not stored, and a Keeper could take the
   studio for broken. *)
let what_is_too_large_for_a_keeper_is_said ~sw folder =
  let run = two_drafts ~sw folder in
  let poster = "\x89PNG\r\n\x1a\n" ^ String.make Reply.most_in_a_file '\000' in
  let tar = packed "slow-bread" [ "DESIGN.md", guide; "print/poster.png", poster ] in
  goes_out run ~tar;
  let says more called bytes =
    let answer = read run (("of", release) :: more) in
    files "it is not sent" [] answer.files;
    has answer.text (Printf.sprintf "%s has %d bytes, and a Keeper receives files of up to %d." called
                       (String.length bytes) Reply.most_in_a_file) in
  says [] "slow-bread-1.0.0.tar" tar;
  says [ "file", string "slow-bread-1.0.0.tar" ] "slow-bread-1.0.0.tar" tar;
  says [ "file", string "print/poster.png" ] "print/poster.png" poster

(* The engine is another program. What it packed is read before it is kept. *)
let what_cannot_be_read_is_refused () =
  let refused what tar = match Carried.read ~design:"slow-bread" tar with
    | Error (_ : string) -> ()
    | Ok _ -> Alcotest.failf "%s is taken for a release" what in
  refused "nothing" "";
  refused "a piece of it" (String.sub tar 0 (String.length tar - 3 * block));
  refused "another design" (packed "ferry" [ "DESIGN.md", guide ]);
  refused "a tar without a list" (Design_studio_called.tar [ "slow-bread/DESIGN.md", guide ]);
  (* Everything as it is, its list too, and this for the font. *)
  let with_a_font said = Design_studio_called.tar (List.filter_map (fun (path, bytes) ->
      let bytes = if String.equal path "fonts/bread.woff2" then said bytes else Some bytes in
      Option.map (fun bytes -> "slow-bread/" ^ path, bytes) bytes)
      (ok (Carried.read ~design:"slow-bread" tar)).files) in
  ignore (ok (Carried.read ~design:"slow-bread" (with_a_font Option.some)) : Carried.t);
  refused "one that lacks a file of its list" (with_a_font (Fun.const None));
  refused "one with a part of a file" (with_a_font (fun bytes -> Some (String.sub bytes 0 (String.length bytes - 1))));
  refused "a list that is no JSON" (Design_studio_called.tar [ "slow-bread/release.json", "{" ])

let () =
  let test name run = Alcotest.test_case name `Quick run in
  Alcotest.run "design_studio_went_out" [
    "a release", [
      test "is read by every Keeper" (with_folder every_keeper_reads_it);
      test "gives its files as they are" (with_folder a_file_comes_as_it_is);
      test "says what is too large for a Keeper" (with_folder what_is_too_large_for_a_keeper_is_said);
      test "is refused when it cannot be read" what_cannot_be_read_is_refused ] ]
