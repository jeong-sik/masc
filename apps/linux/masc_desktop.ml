(* masc-desktop, the Linux Keeper chat app
   (docs/rfc/RFC-native-keeper-chat-clients.md D6). This layer only opens the
   window; the Keeper list and the chat come in later layers. GTK is called
   from the main domain only, and the loop is GMain.main (D6 rules 1 and 2). *)

let () =
  ignore (GMain.init ());
  let window = GWindow.window ~title:"masc" ~width:760 ~height:480 () in
  ignore (window#connect#destroy ~callback:GMain.quit);
  ignore (GMisc.label ~text:"masc" ~packing:window#add ());
  window#show ();
  GMain.main ()
