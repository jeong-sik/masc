open Alcotest
module Graphics = Masc_tui_term.Graphics
module Probe = Masc_tui_term.Probe

let apc = "\x1b_G"
let st = "\x1b\\"

let bodies text =
  let rec loop offset acc =
    match String.index_from_opt text offset '\x1b' with
    | None ->
        if offset < String.length text then
          failf "bytes outside an escape: %S"
            (String.sub text offset (String.length text - offset));
        List.rev acc
    | Some start ->
        if start <> offset then
          failf "bytes before an escape: %S"
            (String.sub text offset (start - offset));
        let after = start + String.length apc in
        if
          String.length text < after
          || not (String.equal (String.sub text start (String.length apc)) apc)
        then failf "escape does not open with APC G: %S" text;
        let rec find_terminator index =
          if index + String.length st > String.length text then
            failf "escape never terminated: %S" text
          else if String.equal (String.sub text index (String.length st)) st then
            index
          else find_terminator (index + 1)
        in
        let stop = find_terminator after in
        loop
          (stop + String.length st)
          (String.sub text after (stop - after) :: acc)
  in
  loop 0 []

let keys_and_payload body =
  match String.index_opt body ';' with
  | None -> failf "escape body has no payload separator: %S" body
  | Some cut ->
      ( String.split_on_char ',' (String.sub body 0 cut),
        String.sub body (cut + 1) (String.length body - cut - 1) )

let test_chunked_replace_png_roundtrip () =
  let data = String.init 9000 (fun index -> Char.chr (index mod 256)) in
  let mem_id = Graphics.image_id Graphics.Memory_diagram in
  let escapes =
    Graphics.replace_png ~image_id:mem_id ~placement_id:1 ~data ~rows:20 ~cols:40
      ~crop:None
  in
  let all = bodies escapes in
  check bool "9kB splits across multiple chunks" true (List.length all >= 3);
  List.iteri
    (fun index body ->
      let keys, _ = keys_and_payload body in
      let last = index = List.length all - 1 in
      let expected = if last then "m=0" else "m=1" in
      check bool (Printf.sprintf "chunk %d has %s" index expected) true
        (List.exists (String.equal expected) keys);
      if index = 0 then
        List.iter
          (fun req ->
            check bool ("first chunk has " ^ req) true
              (List.exists (String.equal req) keys))
          [
            "f=100";
            "a=T";
            Printf.sprintf "i=%d" mem_id;
            "p=1";
            "C=1";
            "r=20";
            "c=40";
            "q=2";
          ]
      else
        List.iter
          (fun key ->
            check bool "continuation carries only m=" true
              (String.starts_with ~prefix:"m=" key))
          keys)
    all;
  let payload =
    all |> List.map (fun b -> snd (keys_and_payload b)) |> String.concat ""
  in
  match Base64.decode payload with
  | Ok decoded -> check string "arrives byte for byte" data decoded
  | Error (`Msg detail) -> failf "payload is not base64: %s" detail

let test_empty_and_slot_ids () =
  check string "empty replace_png returns empty string" ""
    (Graphics.replace_png ~image_id:56 ~placement_id:1 ~data:"" ~rows:4 ~cols:10
       ~crop:None);
  let ids = List.map Graphics.image_id Graphics.all_of_image in
  check int "every slot has a unique image_id" (List.length ids)
    (List.length (List.sort_uniq Int.compare ids));
  check bool "Memory_diagram has dedicated positive slot id" true
    (Graphics.image_id Graphics.Memory_diagram > 0);
  check bool "resource_image_id disjoint from fixed slots" true
    (List.for_all (fun id -> id <> Graphics.resource_image_id 0) ids);
  check int "negative resource_image_id clamps to 0x10000" 0x10000
    (Graphics.resource_image_id (-5))

let test_put_png_and_viewport () =
  let crop = Some { Graphics.top_px = 40; height_px = 120 } in
  let mem_id = Graphics.image_id Graphics.Memory_diagram in
  (match
     Graphics.put_png ~image_id:mem_id ~placement_id:1 ~rows:8 ~cols:40 ~crop
     |> bodies
   with
   | [ body ] ->
       check bool "put_png has no payload" false (String.contains body ';');
       let pkeys = String.split_on_char ',' body in
       List.iter
         (fun req -> check bool ("put_png has " ^ req) true (List.mem req pkeys))
         [
           "a=p";
           Printf.sprintf "i=%d" mem_id;
           "p=1";
           "r=8";
           "c=40";
           "y=40";
           "h=120";
           "q=2";
         ]
   | _ -> fail "expected single put_png escape");

  let view : Graphics.viewport_window =
    { x = 120; y = 40; width = 320; height = 160; columns = 40; rows = 10 }
  in
  let vp_keys, vp_payload =
    Graphics.place_viewport ~image_id:mem_id ~data:"png-bytes" view
    |> bodies |> List.hd |> keys_and_payload
  in
  List.iter
    (fun req -> check bool ("viewport has " ^ req) true (List.mem req vp_keys))
    [
      Printf.sprintf "i=%d" mem_id;
      "x=120";
      "y=40";
      "w=320";
      "h=160";
      "c=40";
      "r=10";
      "a=T";
      "q=2";
    ];
  check string "viewport payload roundtrips" "png-bytes"
    (Base64.decode_exn vp_payload);
  let put_vp = Graphics.put_viewport ~image_id:mem_id view in
  check bool "put_viewport carries no payload" false (String.contains put_vp ';')

let test_deletes_iterm2_tmux_and_protocol () =
  (match bodies (Graphics.delete_placement ~image_id:56 ~placement_id:1) with
   | [ body ] ->
       let keys = String.split_on_char ',' body in
       List.iter
         (fun req ->
           check bool ("delete_placement " ^ req) true (List.mem req keys))
         [ "a=d"; "d=i"; "i=56"; "p=1"; "q=2" ];
       check bool "delete_placement does not free pixels" false
         (List.mem "d=I" keys)
   | _ -> fail "expected single delete_placement escape");
  (match bodies (Graphics.delete_image ~image_id:56) with
   | [ body ] ->
       let keys = String.split_on_char ',' body in
       List.iter
         (fun req -> check bool ("delete_image " ^ req) true (List.mem req keys))
         [ "a=d"; "d=I"; "i=56"; "q=2" ]
   | _ -> fail "expected single delete_image escape");

  let it2 =
    Graphics.iterm2_place ~data:"img" { Graphics.columns = 30; rows = 15 }
  in
  check bool "iTerm2 OSC 1337 prefix" true
    (String.starts_with
       ~prefix:"\x1b]1337;File=inline=1;width=30;height=15;preserveAspectRatio=1:"
       it2);
  check bool "iTerm2 BEL terminator" true (String.ends_with ~suffix:"\x07" it2);
  check string "iTerm2 empty returns empty" ""
    (Graphics.iterm2_place ~data:"" { Graphics.columns = 10; rows = 10 });

  let payload = Graphics.delete_image ~image_id:56 in
  let wrapped = Graphics.tmux_wrapped payload in
  check bool "tmux DCS prefix" true
    (String.starts_with ~prefix:"\x1bPtmux;" wrapped);
  check bool "tmux ST suffix" true (String.ends_with ~suffix:"\x1b\\" wrapped);
  let inner = String.sub wrapped 7 (String.length wrapped - 9) in
  let undoubled =
    String.concat "\x1b"
      (String.split_on_char '\x1b' inner |> List.filteri (fun i _ -> i mod 2 = 0))
  in
  check string "tmux undoubling roundtrip" payload undoubled;
  check string "tmux_wrapped empty returns empty" "" (Graphics.tmux_wrapped "");

  check bool "Kitty supported -> Kitty_protocol" true
    (Graphics.equal_graphics_protocol Graphics.Kitty_protocol
       (Graphics.protocol_of_probe ~graphics:(Some Probe.Graphics_supported)
          ~term_program:None));
  check bool "Refused + iTerm.app -> ITerm2_protocol" true
    (Graphics.equal_graphics_protocol Graphics.ITerm2_protocol
       (Graphics.protocol_of_probe
          ~graphics:(Some (Probe.Graphics_refused "NO"))
          ~term_program:(Some "iTerm.app")));
  List.iter
    (fun tp ->
      check bool
        (Printf.sprintf "Unreported + %s -> Kitty_protocol" tp)
        true
        (Graphics.equal_graphics_protocol Graphics.Kitty_protocol
           (Graphics.protocol_of_probe ~graphics:None ~term_program:(Some tp)));
      check bool
        (Printf.sprintf "Explicit Graphics_refused + %s -> Unsupported_protocol"
           tp)
        true
        (Graphics.equal_graphics_protocol Graphics.Unsupported_protocol
           (Graphics.protocol_of_probe
              ~graphics:(Some (Probe.Graphics_refused "ENOTSUP"))
              ~term_program:(Some tp))))
    [ "ghostty"; "Ghostty"; "WezTerm"; "wezterm"; "kitty"; "KITTY" ];
  check bool "Unreported + other -> Unsupported_protocol" true
    (Graphics.equal_graphics_protocol Graphics.Unsupported_protocol
       (Graphics.protocol_of_probe ~graphics:None ~term_program:(Some "xterm")));

  let env_of pairs k = List.assoc_opt k pairs in
  check (option string) "Ghostty outside tmux preserves TERM_PROGRAM"
    (Some "ghostty")
    (Graphics.effective_term_program
       ~getenv:
         (env_of [ ("TERM", "xterm-ghostty"); ("TERM_PROGRAM", "ghostty") ]));
  check (option string) "xterm-kitty without TERM_PROGRAM infers kitty"
    (Some "kitty")
    (Graphics.effective_term_program
       ~getenv:(env_of [ ("TERM", "xterm-kitty") ]));
  check (option string) "TMUX masks inherited ghostty TERM_PROGRAM" None
    (Graphics.effective_term_program
       ~getenv:
         (env_of
            [
              ("TERM", "tmux-256color");
              ("TERM_PROGRAM", "ghostty");
              ("TMUX", "/tmp/tmux-1000/default,123,0");
            ]));
  check (option string) "STY (screen) masks inherited wezterm TERM_PROGRAM" None
    (Graphics.effective_term_program
       ~getenv:
         (env_of
            [
              ("TERM", "screen-256color");
              ("TERM_PROGRAM", "WezTerm");
              ("STY", "1234.pts-0.host");
            ]));
  check bool "tmux + graphics=None -> Unsupported_protocol" true
    (Graphics.equal_graphics_protocol Graphics.Unsupported_protocol
       (Graphics.protocol_of_probe ~graphics:None
          ~term_program:
            (Graphics.effective_term_program
               ~getenv:
                 (env_of
                    [
                      ("TERM", "tmux-256color");
                      ("TERM_PROGRAM", "ghostty");
                      ("TMUX", "/tmp/tmux-1000/default,123,0");
                    ]))));
  check bool "tmux + Graphics_supported -> Kitty_protocol" true
    (Graphics.equal_graphics_protocol Graphics.Kitty_protocol
       (Graphics.protocol_of_probe ~graphics:(Some Probe.Graphics_supported)
          ~term_program:None))

let () =
  run "masc_tui_v2_graphics"
    [
      ( "kitty_and_iterm2",
        [
          test_case "chunked replace_png roundtrip & m= flags" `Quick
            test_chunked_replace_png_roundtrip;
          test_case "empty payloads & unique slot IDs" `Quick
            test_empty_and_slot_ids;
          test_case "put_png & viewport window encoding" `Quick
            test_put_png_and_viewport;
          test_case "delete sequences, iTerm2, tmux, protocol_of_probe" `Quick
            test_deletes_iterm2_tmux_and_protocol;
        ] );
    ]
